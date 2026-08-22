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

/// The decrypted roster of ONE Click PLUS the fail-loud signal (#457). `roster` is the same
/// `personID -> plaintext template blobs` map recognition has always consumed; behaviour there is
/// UNCHANGED. `undecryptablePersonIDs` is the ADDITIVE part: persons for whom this device HELD the
/// group-key version (so it SHOULD have been able to decrypt) yet every one of their slots failed
/// to open — an orphaned/corrupt enrolment that previously VANISHED silently (a `try?` + `continue`
/// per row) and was treated as a stranger. Surfacing it lets the camera say so out loud instead of
/// quietly dropping the face.
///
/// CRITICAL DISTINCTION — this set is NOT "everyone I couldn't decrypt." A person whose row version
/// this device does NOT hold (a removed member, or a roster simply not distributed to me) is the
/// legitimate fail-closed case and is NEVER in this set. Only persons we held the key for but whose
/// content-key/embedding still would not open are flagged. A person with SOME slots decrypted (and
/// thus present in `roster` with a non-empty array) is NOT undecryptable — partial success is fine.
struct DecryptedRoster: Equatable {
    /// `personID -> plaintext 2048-byte template blobs` (in slot order). The recognition roster,
    /// unchanged: empty arrays are pruned exactly as before, so a person who decrypted to nothing
    /// is absent here.
    let roster: [UUID: [Data]]
    /// Persons this device HELD the group-key version for, but whose content-key unwrap / embedding
    /// open failed for EVERY slot — orphaned/corrupt enrolment, NOT "not distributed to me." Empty
    /// in the clean case. UUIDs only ever leave this set as ids + counts (never key/template bytes).
    let undecryptablePersonIDs: Set<UUID>
    /// FAIL-LOUD (ADR-0019 Option D, #495): TRUE when this Click HAS opted-in roster rows but this
    /// device holds NO group-key version for it at all — the orphan signature of a lost device
    /// identity key (every wrap fails to unwrap, so `held` is empty even though rows exist). This is a
    /// DIFFERENT, WHOLE-CLICK case from `undecryptablePersonIDs` (#457, the per-person "held the key
    /// but the template wouldn't open"): here the device holds NO key, so the Click vanishes entirely
    /// and is otherwise indistinguishable from "nobody opted in." Set ONLY for `held.isEmpty &&
    /// !rows.isEmpty`; the legitimate empty-roster case (no rows) and the "I hold an older version but
    /// not the row's version" per-row miss are NOT flagged here. UUIDs/counts only ever leave the
    /// crypto boundary (never key/template bytes).
    let groupKeyUnavailable: Bool

    init(roster: [UUID: [Data]], undecryptablePersonIDs: Set<UUID> = [],
         groupKeyUnavailable: Bool = false) {
        self.roster = roster
        self.undecryptablePersonIDs = undecryptablePersonIDs
        self.groupKeyUnavailable = groupKeyUnavailable
    }
}

/// The crypto seam the roster provider depends on — decrypt ONE Click's opted-in roster into
/// `personID -> plaintext template blobs` (PROTOCOL.md §7.3). Named as a one-method protocol so
/// the provider can be unit-tested with a double instead of a live `CryptoCore` + Secure Enclave.
/// `CryptoCore` implements it (its `decryptRoster(clickID:)` seam), so the production conformance
/// adds nothing to its behaviour. The union calls this ONCE PER applicable Click and merges the
/// results — the crypto is already per-Click and pure, so the union is "decrypt each, merge,"
/// not new cryptography (recognition-union spec §4.1).
protocol RosterDecrypting {
    /// The decrypted roster of one Click — `personID -> plaintext 2048-byte template blobs` (in
    /// slot order) PLUS the fail-loud `undecryptablePersonIDs` (#457). Throws when the core is not
    /// bootstrapped, or propagates any Storage-Port error — every throw is treated as fail-closed
    /// PER CLICK by the provider (that one Click contributes nothing; the union of the survivors is
    /// still correct and safe). The fail-loud signal rides INSIDE the returned value, so it is
    /// purely additive: callers that only read `.roster` see the unchanged recognition behaviour.
    ///
    /// Not declared `Sendable`: `CryptoCore` (the production conformer) is a reference type
    /// holding mutable key handles and is intentionally not `Sendable`; it is used here exactly
    /// as `EnrolmentBackendWriter` uses it (held as the app-wide `Backend.crypto` and called
    /// across `await`), which the project's Swift 5 concurrency mode allows.
    func decryptRoster(clickID: UUID) async throws -> DecryptedRoster
}

extension CryptoCore: RosterDecrypting {}

/// The Click-name decrypt seam — open one Click's name ciphertext (sealed under the Click's group
/// key, migration 0023) into plaintext, or `nil` (fail-closed) when the account holds no group key
/// for it (PROTOCOL.md §6 / spec §6). Named as a one-method protocol so the provider can be unit-
/// tested with a double instead of a live `CryptoCore` + Secure Enclave. `CryptoCore` implements it
/// (its `openClickName(_:forClick:)` seam). The chip needs the human-readable Click name, which is
/// no longer on the wire (the wire carries ciphertext), so the provider decrypts it the same way it
/// decrypts the roster — with the held group key. Not `Sendable` for the same reason as
/// `RosterDecrypting` (`CryptoCore` is a reference type holding mutable key handles).
protocol ClickNameDecrypting {
    func openClickName(_ ciphertext: Data?, forClick clickID: UUID) async throws -> String?
}

extension CryptoCore: ClickNameDecrypting {}

/// The membership-list seam — "which Clicks am I in, and what is my role in each?" The union lists
/// the caller's Clicks (`list_my_clicks`, migration 0016) and keeps only the ones it can capture
/// under. `ApiClient` already implements `listMyClicks`, so the production conformance adds nothing;
/// a test substitutes a double returning seeded `MyClickRow`s. This REPLACES the single-active-Click
/// stamp on the recognition path (recognition-union spec §3 / §8).
protocol MembershipListing: Sendable {
    func listMyClicks() async throws -> [MyClickRow]
}

extension ApiClient: MembershipListing {}

/// The premises-list seam — "what are the geofences of my Clicks?" The union fetches premises
/// (`list_my_premises`, migration 0021) and resolves scope on-device (point-in-polygon, §5).
/// `ApiClient` already implements `listMyPremises`; a test substitutes a double returning seeded
/// `PremisesRow`s.
protocol PremisesListing: Sendable {
    func listMyPremises() async throws -> [PremisesRow]
}

extension ApiClient: PremisesListing {}

/// The id -> display-name source the roster provider bridges in. The decrypted roster ciphertext
/// carries the biometric templates but NOT the names (names are app-domain metadata, never sealed
/// into the recognition ciphertext), so the name is looked up by person id end to end (the phone
/// owns the person id, migration 0013, so local id == server id). This is a NAME bridge only: the
/// name string is NEVER read for the recognition templates (those come exclusively from the
/// decrypted backend roster — the fail-closed contract).
///
/// ## #473 — names are SERVER-sourced so they survive a reinstall
///
/// The owner's enrolment names are E2EE at rest on the server (`fetch_my_persons`, migration 0020):
/// each row carries the display name as ciphertext the owner decrypts on-device with the person's
/// content key (recovered VAULT-FIRST, so it survives a stale/duplicate home Click). The production
/// source (`ServerBackedNameSource`) holds an in-memory cache rebuilt from that server read via
/// `refresh()`, and `nameByID()` returns the cached snapshot synchronously. The previous local-only
/// source (`RosterStoreNameSource`) is wiped on uninstall, so the viewfinder label + the "your
/// people" list lost their names on reinstall; the server source rebuilds them.
protocol RosterNameSource {
    /// A snapshot map of person id -> display name. Absent ids fall back to a neutral placeholder.
    /// Synchronous: the roster reconstruction reads it inline, so a server-backed source returns its
    /// CACHE here and refreshes that cache out of band via `refresh()`.
    func nameByID() -> [UUID: String]

    /// Rebuild the name cache from its durable source (the server, for `ServerBackedNameSource`).
    /// Called by the provider BEFORE it reads `nameByID()`, so each roster fetch (cold start, app
    /// foreground, a teach refresh) re-sources names that a reinstall would otherwise have lost. A
    /// purely local source (the test/offline `RosterStoreNameSource`) has nothing to rebuild and gets
    /// the default no-op, so existing wiring keeps compiling and behaving exactly as before.
    func refresh() async
}

extension RosterNameSource {
    /// Default no-op: a local-only source has no durable backing store to rebuild from.
    func refresh() async {}
}

/// A LOCAL-only `RosterNameSource`: the on-device `RosterStore`, read for names only. `RosterStore`
/// is thread-safe (its `all()` serialises through an internal queue), so this is safe to call from
/// the provider's async context. Used by unit tests (a deterministic, network-free name bridge) and
/// as the OFFLINE seed the server source falls back to for a just-enrolled person not yet refreshed
/// from the server. It is NO LONGER the production name source — see `ServerBackedNameSource` (#473).
struct RosterStoreNameSource: RosterNameSource {
    let store: RosterStore
    func nameByID() -> [UUID: String] {
        Dictionary(store.all().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The PRODUCTION `RosterNameSource` (#473): owner enrolment names sourced from the SERVER so they
/// survive uninstall + reinstall. The local `RosterStore` is wiped on uninstall; recognition and the
/// cross-Click "recognised-people" list already rebuild from the server, but the viewfinder LABEL and
/// the "your people" list still read names from the local roster — this closes that gap.
///
/// ## How a name resolves (mirrors `PeopleExposureModel`'s decrypt-on-read path)
///
/// `refresh()` lists the owner's persons (`fetch_my_persons`, guardianship-gated, migration 0020) and
/// resolves each one's name on-device, in priority order:
///   * ciphertext present + decryptable → the SERVER name (the durable, reinstall-surviving source),
///     decrypted with the person's content key recovered VAULT-FIRST under the owner's home Click;
///   * legacy/backfill row (`nameNeedsBackfill`, nil ciphertext) → the LOCAL roster name (no server
///     plaintext is ever returned — server-blindness — so the device is the source of truth here);
///   * ciphertext present but UNDECRYPTABLE → FAIL-CLOSED on the server name, then fall back to the
///     LOCAL roster name (the device enrolled this person, so its local name is correct), exactly as
///     the recognised-people list does — never silently blanks a name it could fall back to.
/// The resolved map replaces the cache; `nameByID()` returns it synchronously.
///
/// ## Cache + offline seed
///
/// The cache is an in-memory (session) map, seeded from the local roster at construction so a
/// just-enrolled person — and the offline case (no network / not signed in) — still shows a name
/// before the first successful `refresh()`. A failed refresh (transport error, not signed in, no home
/// Click) keeps the last-good cache and is logged loudly; it never blanks names. After a reinstall the
/// local seed is empty, the first `refresh()` rebuilds the cache from the server, and nothing
/// user-visible is permanently lost.
///
/// This source NEVER reads the local roster for recognition templates — only for names, and only as
/// the seed/legacy/fail-closed fallback. The recognition templates come exclusively from the decrypted
/// backend roster (the fail-closed contract is untouched).
final class ServerBackedNameSource: RosterNameSource, @unchecked Sendable {
    /// The owner's people read (`fetch_my_persons`). `ApiClient` already conforms via `MyPersonsReadApi`.
    private let api: MyPersonsReadApi
    /// The signed-in account (the home Click the content key is recovered under is keyed by it).
    private let accountIDs: AccountIDProviding
    /// The owner's home (family) Click — passed as the `inClick` to `openOwnedDisplayName`, whose
    /// recovery is vault-FIRST and therefore home-Click-INDEPENDENT in the normal case (the home Click
    /// is only the group-key fallback). Mirrors `backfillLegacyPersonNames`.
    private let homeClick: HomeClickStore
    /// Decrypt one server row's name ciphertext on-device, or `nil` (fail-closed) when it can't be
    /// opened. Default wires `CryptoCore.openOwnedDisplayName` against the shared backend crypto.
    private let decryptName: (MyPersonRow, UUID) async -> String?
    /// The device's LOCAL roster name for a person id — the offline/seed source, the legacy-row
    /// fallback, and the fail-closed-decrypt fallback. Default reads the shared `RosterStore`.
    private let localName: (UUID) -> String?
    /// A snapshot of ALL local roster names — the construction-time cache seed (so a name shows before
    /// the first refresh, including a just-enrolled person and the offline case).
    private let localNamesSnapshot: () -> [UUID: String]

    /// Serialises the cache. `nameByID()` is called synchronously from the provider's async body and
    /// `refresh()` writes from an async context, so a lock keeps the snapshot consistent without making
    /// the read `async` (the protocol is synchronous on purpose — see `RosterNameSource`).
    private let lock = NSLock()
    private var cache: [UUID: String]
    /// The owner's person rows from the last successful `refresh()` (lock-guarded). Exposed so the
    /// "My Family" list can rebuild its ROW set from the server too — not just names — so a person
    /// whose LOCAL roster row was wiped by a reinstall still REAPPEARS (the row-survival half of
    /// #473). Empty until the first successful refresh; never blanks once seeded.
    private var rows: [MyPersonRow] = []

    private static let log = Logger(subsystem: "camera.myclick", category: "ServerBackedNames")

    init(api: MyPersonsReadApi = Backend.api,
         accountIDs: AccountIDProviding = AuthServiceAccountIDProvider(),
         homeClick: HomeClickStore = AppSettingsHomeClickStore(),
         decryptName: ((MyPersonRow, UUID) async -> String?)? = nil,
         localName: ((UUID) -> String?)? = nil,
         localNamesSnapshot: (() -> [UUID: String])? = nil) {
        self.api = api
        self.accountIDs = accountIDs
        self.homeClick = homeClick
        self.decryptName = decryptName ?? { row, clickID in
            // Decrypt the server name ciphertext with the person's content key, recovered VAULT-FIRST
            // under the home Click. Fail-closed: any problem (not entitled, tampered ciphertext, crypto
            // not bootstrapped, no recoverable key) yields nil and the caller falls back to the local name.
            let bytes = row.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
            return try? await Backend.crypto.openOwnedDisplayName(bytes, forOwnedPerson: row.personID, inClick: clickID)
        }
        // Fallback closures for when no store-backed reads are injected (previews / a bare `init`). They
        // mint a fresh `RosterStore.production()` per call — a pure warm READ, safe since the destructive
        // §4.8 reconcile is no longer a construction side effect (DP3). The production path never hits
        // these: `production(store:)` injects reads over the ONE shared store, avoiding the redundant
        // construction entirely. `ServerBackedNameSource.production(store:)` is the wired seam.
        let resolveLocal = localName ?? { id in
            RosterStore.production().all().first(where: { $0.id == id })?.name
        }
        self.localName = resolveLocal
        self.localNamesSnapshot = localNamesSnapshot ?? {
            Dictionary(RosterStore.production().all().map { ($0.id, $0.name) },
                       uniquingKeysWith: { first, _ in first })
        }
        // Seed the cache from the local roster so a name shows before the first successful refresh.
        self.cache = self.localNamesSnapshot()
    }

    /// The production name source, wired to read the ONE shared `RosterStore` for its local-name
    /// fallbacks (the seed cache, the legacy-row name, the fail-closed-decrypt fallback). Threading the
    /// shared store here is what keeps name resolution off the fresh-`RosterStore.production()` path
    /// (DP3): a hot per-name read never builds a throwaway store — it reads the same object the app
    /// enrols into.
    static func production(store: RosterStore) -> ServerBackedNameSource {
        ServerBackedNameSource(
            localName: { id in store.all().first(where: { $0.id == id })?.name },
            localNamesSnapshot: {
                Dictionary(store.all().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            })
    }

    /// The cached snapshot — synchronous, read inline by the roster reconstruction.
    func nameByID() -> [UUID: String] {
        lock.lock(); defer { lock.unlock() }
        return cache
    }

    /// The owner's persons from the last successful `refresh()` — the reinstall-surviving ROW source
    /// for the "My Family" list (the row-survival half of #473). Synchronous snapshot, lock-guarded;
    /// pair it with `nameByID()` (both are populated by the same `refresh()`, one server round-trip).
    func ownedPersons() -> [MyPersonRow] {
        lock.lock(); defer { lock.unlock() }
        return rows
    }

    /// Rebuild the cache from the server (the durable, reinstall-surviving source). Fail-soft: a
    /// transport error / not-signed-in / no-home-Click keeps the last-good cache and is logged loudly,
    /// never blanks names. A per-row decrypt miss falls back to the local roster name (the device
    /// enrolled the person, so its local name is correct), exactly as the recognised-people list does.
    func refresh() async {
        guard let accountID = await accountIDs.currentAccountID() else {
            // Not signed in → nothing on the server to source. Keep the local-seeded cache as-is.
            return
        }
        let clickID = homeClick.homeClickID(forAccount: accountID)
        let persons: [MyPersonRow]
        do {
            persons = try await api.fetchMyPersons()
        } catch {
            // Fail-soft: the durable names already showed from the last-good cache; a blip never blanks
            // them. Logged loudly (privacy-safe — no name bytes) so a persistent failure is visible.
            Self.log.error(
                "fetch_my_persons failed for name refresh (keeping last-good cache): \(String(describing: error), privacy: .public)")
            return
        }

        var resolved: [UUID: String] = [:]
        for person in persons {
            if person.nameNeedsBackfill {
                // Legacy row: the server has no ciphertext yet — the device's local name is the truth.
                if let local = localName(person.personID) { resolved[person.personID] = local }
            } else if let clickID, let name = await decryptName(person, clickID) {
                // The durable server name (reinstall-surviving), decrypted on-device.
                resolved[person.personID] = name
            } else if let local = localName(person.personID) {
                // Fail-closed on the server decrypt (or no home Click to recover under), but the device
                // enrolled this person → its local name is correct. Mirrors the recognised-people list.
                resolved[person.personID] = local
            }
            // else: no resolvable name → absent; the caller uses its neutral placeholder (no leak).
        }

        lock.lock(); cache = resolved; rows = persons; lock.unlock()
    }
}

/// Builds the camera's recognition roster as the PREMISES-SCOPED UNION of every Click the
/// photographer can capture under (recognition-union spec §3) — replacing the single manually
/// stamped "active Click" with the model the founding brief and `PROTOCOL.md` §7.1 already
/// describe: recognition is computed from photographer identity, automatically. There is no
/// shutter-time Click picker; the union is the union of the photographer's `can_capture` +
/// `active` Clicks, each scoped by its premises (location), de-duplicated by person.
///
/// ## The computation (spec §3)
///
/// 1. Signed in? No account id -> `.empty(.signedOut)`.
/// 2. List my Clicks; keep `canCapture == true && state == .active`. Empty -> `.noCaptureClick` — but
///    NOT before step 3's premises read, so the snapshot still carries hub placements (see step 3b).
/// 3. Resolve premises per Click, partition into APPLICABLE vs out-of-scope:
///      * no premises  -> always applicable (the unrestricted, warned, always-on case);
///      * has premises -> applicable iff the device location is inside an active polygon (§5);
///      * location required but unavailable -> those Clicks are NOT applicable (fail-closed —
///        never assumed inside); no-premises Clicks are unaffected.
///    No applicable Clicks -> `.empty(.outOfPremises)`.
/// 4. Decrypt each applicable Click (per-Click fail-closed), MERGE de-duplicating by personID (§4.2).
/// 5. Reconstruct `[EnrolledPerson]`; outcome `.ready(contributing:)` / `.emptyRoster` / `.decryptFailed`.
///
/// ## Fail-closed is the load-bearing contract
///
/// Recognition is the gate that keeps a child VISIBLE; everything else is obscured. Every failure
/// path yields an EMPTY roster (`RosterSnapshot.empty`), never a fallback to the local plaintext
/// roster — **except** the family-only emergency path when `list_my_clicks` fails with no hub
/// snapshot (docs/protocol/clicks-hub-offline-sync.md §Hard expiry). Per-Click failures are COMPOSITIONAL: one Click failing to decrypt (transport error, no
/// held key, the SIMULATOR's software-key unwrap failure) removes only THAT Click's contribution;
/// the union of the survivors is still correct and safe. `.decryptFailed` is reported only when
/// applicable Clicks existed and EVERY decrypt failed.
struct BackendRosterProvider {
    private let accountIDs: AccountIDProviding
    private let crypto: RosterDecrypting
    private let clickNames: ClickNameDecrypting
    private let memberships: MembershipListing
    private let premises: PremisesListing
    private let location: LocationResolving
    private let names: RosterNameSource
    private let homeClick: HomeClickStore
    /// Local enrolled people — used ONLY for family-only emergency capture when membership RPCs fail
    /// with no persisted hub snapshot (offline hard expiry).
    private let localRoster: @Sendable () -> [EnrolledPerson]
    /// Injected clock for the event-window evaluation — `Date()` in production, a fixed instant in
    /// tests so the `event` premises window gate is deterministic.
    private let now: @Sendable () -> Date

    private static let log = Logger(subsystem: "camera.myclick", category: "BackendRoster")

    init(accountIDs: AccountIDProviding,
         crypto: RosterDecrypting,
         clickNames: ClickNameDecrypting,
         memberships: MembershipListing,
         premises: PremisesListing,
         location: LocationResolving,
         names: RosterNameSource,
         homeClick: HomeClickStore = AppSettingsHomeClickStore(),
         localRoster: @escaping @Sendable () -> [EnrolledPerson] = { [] },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.accountIDs = accountIDs
        self.crypto = crypto
        self.clickNames = clickNames
        self.memberships = memberships
        self.premises = premises
        self.location = location
        self.names = names
        self.homeClick = homeClick
        self.localRoster = localRoster
        self.now = now
    }

    /// The production provider, wired to the app's shared collaborators: the auth session (account
    /// id), the bootstrapped `CryptoCore` (the per-Click decrypt), the membership + premises reads,
    /// the on-device location resolver, and the local roster as the NAME source only.
    ///
    /// NB: it no longer reads `HomeClickStore` at all — the single-active-Click stamp is RETIRED
    /// from recognition (spec §8). The stamp survives only as the enrolment/provisioning "home
    /// (family) Click" (`HomeClickStore`), a separate concern.
    static func production(store: RosterStore,
                           location: LocationResolving) -> BackendRosterProvider {
        BackendRosterProvider(
            accountIDs: AuthServiceAccountIDProvider(),
            crypto: Backend.crypto,
            clickNames: Backend.crypto,
            memberships: Backend.cachedMemberships,
            premises: Backend.cachedPremises,
            location: location,
            // #473: names are SERVER-sourced (and reinstall-surviving), not read from the wiped-on-
            // uninstall local roster. The server source seeds its cache from the SHARED `store` (so a
            // just-enrolled or offline person still shows) and rebuilds it from `fetch_my_persons` on
            // every refresh. Wired via `.production(store:)` so its local-name reads use the one shared
            // store, never a fresh `RosterStore.production()` per lookup (DP3).
            names: ServerBackedNameSource.production(store: store),
            homeClick: AppSettingsHomeClickStore(),
            localRoster: { store.all() })
    }

    /// A Click contributing (or eligible to contribute) to recognition — id + display name, the
    /// minimum the viewfinder chip needs to report "whose people will this camera recognise here?"
    /// (spec §7.1). Carried by `.ready(contributing:)`. `Identifiable`/`Equatable` so it drops into
    /// a `ForEach` and the snapshot stays `Equatable`.
    struct ClickRef: Equatable, Identifiable, Sendable {
        let clickID: UUID
        let name: String
        var id: UUID { clickID }
    }

    /// WHERE a Click sits relative to the device right now — the placement signal behind the My Clicks
    /// hub's "Here" vs "Elsewhere" sections (item #3). Computed on-device from the SAME premises rows +
    /// location fix the recognition union scopes against, so the hub and the camera never disagree about
    /// which Clicks are live here. `here` means the Click is geo-eligible at this place now (or is
    /// unrestricted/always-on); everything else is `elsewhere`-ish (placed but dormant) or a distinct
    /// degraded reason. This is the REASON a Click is or isn't contributing — surfaced so the hub's
    /// dormant rows are never silent ("why isn't this Click recognising here?").
    enum ClickPlacementReason: Equatable, Sendable {
        /// Contributing to recognition here right now — geo-eligible AND it decrypted at least one
        /// person into the live union. The "Here", actively-recognising case.
        case recognisingHere
        /// Geo-eligible here (at a premises now, or unrestricted/always-on) but the user has MUTED it
        /// this session (eye-off) — so its people are blurred by the user's own choice, NOT by place or
        /// roster. Stays in the "Here" section, shown muted (item #3): mute is a separate axis from geo.
        case mutedHere
        /// Geo-eligible here (or unrestricted) but it contributed NOBODY — nobody is opted into its
        /// recognition roster yet (or, for a member without photographer rights, it has no roster to contribute).
        /// Still "Here" by place; the row says "no people yet" rather than implying the wrong place.
        case hereNoRoster
        /// Placed, but the device is NOT inside any of its active premises right now — the honest
        /// "Elsewhere / not here now" case. The row shows the Click's place name so the user knows WHERE
        /// it would light up.
        case outOfPremises
        /// Placed + premises-gated, but no usable location fix this pass (location unavailable, denied,
        /// or precise location off) — we can't prove we're inside, so fail-closed dormant. Distinct from
        /// `outOfPremises` ("wrong place") so the hub can say "we can't check your places right now."
        case locationUnavailable
        /// The Click has opted-in rows on the wire but this device holds NO group key for it (the
        /// lost-identity-key orphan, ADR-0019 Option D / #495). Dormant for a crypto reason, not a place
        /// one — surfaced distinctly so the hub points at the real fix (re-join / re-admit).
        case orphaned
    }

    /// One Click's placement for the My Clicks hub (item #3): its reason + the active premises label (the
    /// "pin") when it is at a place, and whether it is UNRESTRICTED (always-on, "Anywhere" — the warned,
    /// cautionary case). Computed for every ACTIVE non-family Click the account is in (NOT just capturable
    /// ones — a member without photographer rights still wants to see where a Click applies), de-duplicated by id.
    /// `premisesLabel` is nil for an unrestricted Click (it has no place) or when the read failed. All of
    /// this is ON-DEVICE correlation over `list_my_premises` rows the client already holds — no new server
    /// read, no server learning the device's location.
    struct ClickPlacement: Equatable, Identifiable, Sendable {
        let clickID: UUID
        let reason: ClickPlacementReason
        /// The label of the active premises the device is inside (the "pin" the row shows), or — for an
        /// out-of-premises/dormant placed Click — a representative place label so the row can say WHERE it
        /// would light up. Nil for an unrestricted Click (no place) or when the premises read failed.
        let premisesLabel: String?
        /// True when the Click has NO premises at all — unrestricted, always-on, applies anywhere (the
        /// stark-warning case). Drives the hub's cautionary "Anywhere" marker. Mutually exclusive with a
        /// non-nil `premisesLabel`.
        let isUnrestricted: Bool
        var id: UUID { clickID }

        /// True for the placement reasons that belong in the hub's "Here" section: actively recognising,
        /// muted-but-here, or here-with-no-roster. Everything else is dormant/elsewhere.
        var isHere: Bool {
            switch reason {
            case .recognisingHere, .mutedHere, .hereNoRoster: return true
            case .outOfPremises, .locationUnavailable, .orphaned: return false
            }
        }
    }

    /// Why the roster is what it is — surfaced to the viewfinder so a degraded (everyone-obscured)
    /// state is never silent. `.ready` carries a non-empty recognition roster AND which Clicks
    /// contributed (the chip); every other case is a fail-closed EMPTY roster with a reason for the
    /// loud banner.
    enum RosterOutcome: Equatable {
        /// At least one person was reconstructed — recognition is live. `contributing` is the set of
        /// Clicks that actually contributed at least one person, driving the viewfinder chip (§7.1).
        case ready(contributing: [ClickRef])
        /// The NEUTRAL pre-verdict state (#F12): a roster fetch has not produced a verdict yet — the
        /// cold pre-sign-in / mid-restore gap before the first decrypt lands. Distinct from `.signedOut`
        /// (an actual "no account" verdict): `.pending` says "we don't know yet," so the viewfinder's
        /// soft-gate surface shows NOTHING (maps to `NudgeState.none`) rather than flashing a signed-out
        /// card in the sub-frame gap while the app-level gate is still coming down. Still fail-closed for
        /// recognition (an empty roster = everyone obscured); it only suppresses the second-surface card.
        case pending
        /// No signed-in account — nothing to decrypt. (The app provisions a Click on sign-in.)
        case signedOut
        /// Signed in, but no Click I can capture under (no `can_capture` + `active` membership) —
        /// nothing to recognise against. (Replaces the old single-stamp `.noActiveClick`.)
        case noCaptureClick
        /// I have Clicks I can capture under, but NONE currently apply here — every one is
        /// premises-gated and the device is outside all their polygons, or location is unavailable.
        /// An honest, distinct state: the place, not a failure. (New.)
        case outOfPremises
        /// I have premises-gated Clicks AND iOS "Precise Location" is OFF for the app
        /// (`reducedAccuracy`), so the ~km coarse fix can NEVER land inside a house-sized geofence —
        /// premises can't be matched at ALL, regardless of where the device actually is. Distinct
        /// from `.outOfPremises` ("you're at the wrong place") so the banner can tell the user the
        /// real cause and the fix (turn Precise Location on). (Issue #455.)
        case preciseLocationOff
        /// The premises read FAILED, so we cannot prove where any entitled Click applies. We CANNOT
        /// distinguish "this Click genuinely has no premises (unrestricted)" from "this Click's
        /// premises failed to load" — so the only safe rule is to treat NONE as applicable (decrypt
        /// nothing) and say so loudly. Re-applies on the next successful premises read (spec §9/§13).
        case premisesUnavailable
        /// Applicable Clicks existed and EVERY decrypt failed (a genuine crypto/transport fault, or —
        /// on the simulator — the software identity key cannot unwrap a device-Enclave-wrapped group
        /// key). Distinct from "correctly empty."
        case decryptFailed
        /// Applicable Clicks decrypted, but nobody is opted in to any of them yet.
        case emptyRoster
    }

    /// The result of one roster fetch: the recognition roster (EMPTY on every fail-closed path) and
    /// the outcome that produced it. The snapshot the camera matches against is ALWAYS `roster`; the
    /// `outcome` drives the banner + the chip only.
    struct RosterSnapshot: Equatable {
        let roster: [EnrolledPerson]
        let outcome: RosterOutcome
        /// Whether at least one entitled Click is premises-gated (has premises rows) — drives the
        /// location lifecycle (spec §5.2): the camera requests *When In Use* authorization and starts
        /// location updates ONLY when this is `true`. A user whose entitled Clicks are all unrestricted
        /// (`false`) is NEVER prompted for location. Defaults to `false` (the zero-permission default).
        let locationNeeded: Bool
        /// FAIL-LOUD (#457): persons who decrypted NOWHERE despite this device holding the group key for
        /// them in some applicable Click — an orphaned/corrupt enrolment that would otherwise vanish
        /// silently and be obscured like a stranger. INDEPENDENT of `outcome`: recognition can be fully
        /// `.ready` AND still carry an undecryptable person (one bad enrolment among many good ones). It
        /// is the union ACROSS Clicks MINUS anyone present in the merged recognition roster — a person
        /// undecryptable in Click A but decryptable in Click B IS being recognised, so is not flagged.
        /// Drives a separate, non-blocking informational banner; never changes the recognition roster.
        /// Empty in the clean case and on every fail-closed path. UUIDs only (no key/template bytes).
        let undecryptablePersonIDs: Set<UUID>

        /// FAIL-LOUD (ADR-0019 Option D, #495): the applicable Click ids whose roster decrypt reported
        /// `groupKeyUnavailable` — they HAVE opted-in rows but this device holds NO group-key version
        /// for them (the lost-device-identity-key orphan), so their people vanish from recognition and
        /// are otherwise indistinguishable from "nobody opted in." INDEPENDENT of `outcome`: recognition
        /// can be fully `.ready` from OTHER Clicks while one Click is orphaned. A DIFFERENT case from
        /// `undecryptablePersonIDs` (#457, per-person "held the key but a template wouldn't open"); this
        /// is the WHOLE-CLICK "no key at all." Drives a separate, non-blocking informational banner;
        /// never changes the recognition roster, `outcome`, or `anyDecryptSucceeded`. Empty in the clean
        /// case. UUIDs only (no key/template bytes).
        let orphanedClickIDs: Set<UUID>

        /// #480 (corrected, build 892): the ACTIVE Clicks that are the FAMILY Click (`category == .family`).
        /// The Publish bands hide ONLY the family Click — the SAME signal the Clicks list uses to hide My
        /// Family. A peer/school Click ALWAYS shows, even single-member (the earlier member_count<=1
        /// rule wrongly hid a solo tester's every Click). Carried here so the on-device Publish band rack can
        /// filter without a second round-trip. Empty on every fail-closed path. UUIDs only.
        ///
        /// C29: this is a property of the CLICK, so it is derived over every ACTIVE membership — NOT over the
        /// `can_capture`-filtered entitled set. It is a SUPPRESSION signal, and an id missing from it stops
        /// being suppressed, so it must cover every id `streamingClickIDs` can hold.
        let familyClickIDs: Set<UUID>

        /// The account's PUBLISH DESTINATIONS: active, non-family, `streaming_enabled == true` Clicks it also
        /// holds `can_capture` in, from `list_my_clicks()`, in server list order. The Light Table Publish band
        /// rack reads this (not `contributingClickIDs`) so every streaming destination is reachable regardless
        /// of premises-scoped recognition. Empty on every fail-closed path.
        ///
        /// C29 — `can_capture` is part of the predicate. Without it the rack offered a band for every
        /// streaming Click the account merely BELONGS to, and the server refused every flick into one
        /// (`authorize_stream_upload` / `publish_stream_blob` both gate on it). Those RPCs remain the actual
        /// authorisation — relinquishing `can_capture` leaves the group key intact, so only the server can
        /// stop the publish; this list exists so a refused destination is never OFFERED in the first place.
        let streamingClickIDs: [UUID]

        /// Display names for `streamingClickIDs` (same order). On degraded paths the neutral chip label stands
        /// until a `.ready` pass resolves real decrypted names.
        let streamingClickRefs: [ClickRef]

        /// COLD-START SELF-HEAL signal: TRUE when at least one APPLICABLE Click failed its roster decrypt
        /// THIS pass — the symptom of a peer Click whose per-Click group key hasn't finished downloading /
        /// unwrapping yet on a cold app start, so its decrypt threw and that Click silently dropped out of the
        /// premises-scoped union. It is set ONLY for a genuine decrypt-boundary shortfall (the all-applicable-
        /// failed early return, where `anyDecryptFailed` is true, and the `.ready` path where SOME Clicks
        /// decrypted but at least one failed). Every NON-decrypt outcome (`.signedOut`/`.noCaptureClick`/
        /// `.outOfPremises`/`.preciseLocationOff`/`.premisesUnavailable`/`.emptyRoster`, and the malformed-
        /// blobs `.decryptFailed` where the decrypt itself SUCCEEDED) is `false` — those are not transient key-
        /// race shortfalls and must NOT drive a retry (no retry-spam on a place/sign-in state). The viewfinder
        /// reads this to schedule a BOUNDED auto-retry of `refreshRoster()` so the dropped peer Click self-heals
        /// within a few seconds, instead of staying dark until the user reopens the camera. Defaults `false`.
        let hadDecryptShortfall: Bool

        /// ITEM #3: where each ACTIVE non-family Click sits relative to the device right now — its
        /// placement reason ("Here" / "Elsewhere" / a degraded cause) + the active premises label + the
        /// unrestricted ("Anywhere") marker. Drives the My Clicks hub's location-based sections without a
        /// second round-trip: it is computed from the SAME `list_my_premises` rows + location fix the
        /// recognition union already scoped against (on-device correlation; the device location never
        /// leaves the device). Keyed/ordered by `clickID`. Empty on the signed-out / no-Clicks paths and
        /// whenever the membership read failed (the hub then falls back to its own grouping). On-device
        /// only; never sent anywhere.
        let clickPlacements: [ClickPlacement]

        init(roster: [EnrolledPerson], outcome: RosterOutcome, locationNeeded: Bool = false,
             undecryptablePersonIDs: Set<UUID> = [], orphanedClickIDs: Set<UUID> = [],
             familyClickIDs: Set<UUID> = [], streamingClickIDs: [UUID] = [],
             streamingClickRefs: [ClickRef] = [], hadDecryptShortfall: Bool = false,
             clickPlacements: [ClickPlacement] = []) {
            self.roster = roster
            self.outcome = outcome
            self.locationNeeded = locationNeeded
            self.undecryptablePersonIDs = undecryptablePersonIDs
            self.orphanedClickIDs = orphanedClickIDs
            self.familyClickIDs = familyClickIDs
            self.streamingClickIDs = streamingClickIDs
            self.streamingClickRefs = streamingClickRefs
            self.hadDecryptShortfall = hadDecryptShortfall
            self.clickPlacements = clickPlacements
        }

        /// The canonical fail-closed snapshot: an empty roster (everyone obscured) with a reason. No
        /// undecryptable signal is carried on the fail-closed paths — there is no roster to compare it
        /// against and the loud `outcome` banner already covers the degraded state. `hadDecryptShortfall`
        /// is `false` by default and set TRUE only by the all-applicable-failed early return (the one
        /// fail-closed path that IS a decrypt-boundary shortfall) — every other `.empty(...)` outcome is a
        /// place/sign-in/empty state, never a key-race shortfall.
        static func empty(_ outcome: RosterOutcome, locationNeeded: Bool = false,
                          hadDecryptShortfall: Bool = false,
                          streamingClickIDs: [UUID] = [],
                          streamingClickRefs: [ClickRef] = []) -> RosterSnapshot {
            RosterSnapshot(roster: [], outcome: outcome, locationNeeded: locationNeeded,
                           streamingClickIDs: streamingClickIDs, streamingClickRefs: streamingClickRefs,
                           hadDecryptShortfall: hadDecryptShortfall)
        }
    }

    /// Fetch and reconstruct the recognition roster as the premises-scoped union, fail-closed
    /// throughout. Never throws — every error is folded into a `.empty(...)` snapshot (or, for a
    /// per-Click decrypt error, drops only that Click), because the only safe handling of a
    /// recognition error is "obscure everyone." The local plaintext roster is read for templates
    /// ONLY on the family-only emergency path (no hub snapshot + membership RPC failure).
    ///
    /// `mutedClickIDs` is the SESSION-ONLY mute set the My Clicks hub's eye-off toggle drives: an
    /// applicable Click whose id is in this set is dropped from the decrypt loop BEFORE the union, so
    /// ITS people are genuinely not recognised this session (they fall to obscured, like any
    /// non-recognised face) and it never appears in `.ready(contributing:)`. Non-destructive: the set
    /// lives only in memory on the model and resets on relaunch; nothing here persists it. Muting every
    /// applicable Click collapses to the honest `.outOfPremises`/empty-roster shape (no applicable Click
    /// left to recognise), exactly as if none applied — never a crash, never a fallback to plaintext.
    func currentRoster(mutedClickIDs: Set<UUID> = []) async -> RosterSnapshot {
        // (1) Signed in? No session -> nothing to decrypt -> obscure everyone.
        guard let accountID = await accountIDs.currentAccountID() else {
            return .empty(.signedOut)
        }

        // (2) List my Clicks; keep only the ones I can CAPTURE under right now (can_capture +
        //     an active membership). can_capture reflects capture ELIGIBILITY by the Click's ACL
        //     shape (family/peer symmetric -> every active member; school asymmetric -> admin +
        //     selected staff), decoupled from the deferred billing licence (migration 0026 /
        //     ADR-0012). A pending membership, or a school member not yet granted capture,
        //     contributes nothing.
        let myClicks: [MyClickRow]
        do {
            myClicks = try await memberships.listMyClicks()
        } catch {
            if let emergency = familyEmergencySnapshot(accountID: accountID, mutedClickIDs: mutedClickIDs) {
                return emergency
            }
            Self.log.error(
                "listMyClicks failed (fail-closed: empty roster, everyone obscured): \(String(describing: error), privacy: .public)")
            return .empty(.decryptFailed)
        }
        let entitled = myClicks.filter { $0.canCapture && $0.state == .active }
        // The "no Click I can capture under" early return does NOT live here. It sits at (3b) below —
        // AFTER the premises read + the placements closure — so a NON-PHOTOGRAPHER's snapshot still
        // carries hub placements. `resolvePlacements` was always specified over every ACTIVE non-family
        // Click, "NOT just capturable ones"; returning here skipped the premises read entirely and left
        // the My Clicks hub with an empty placement map, which it could only render as a dormant row.

        // #480 (corrected, build 892): hide ONLY the FAMILY Click from the Publish bands — NOT every
        // single-member Click. Carl's real ask was "don't show My Family"; the earlier member_count<=1 rule
        // was too broad (a solo tester's peer/school Clicks all have 1 member and were wrongly hidden too).
        // Use the SAME family signal the Clicks list uses to hide My Family (`category == .family`); a peer
        // or school Click ALWAYS shows, even single-member. Carried on the snapshot so the rack filters with
        // no second round-trip.
        //
        // C29 — DERIVED FROM `myClicks`, NOT FROM `entitled`. "Is this the family Click?" is a property of the
        // CLICK, not of my rights in it, and the consumer (`isFamilyClick`) is a SUPPRESSION signal — so a
        // family Click MISSING from this set stops being suppressed. Keyed off `entitled` (`canCapture &&
        // active`), an account that relinquished `can_capture` on its own family Click emptied
        // `familyClickIDs` and the family band stopped being hidden. That was inert (a family Click can never
        // reach the rack — `streamingRows` below excludes `.family` outright), but the two sets are read
        // against each other BY ID at render time, so they must be derived over the same population or the
        // pairing is only accidentally correct. `state == .active` is kept deliberately: that is exactly the
        // population `streamingRows` can draw from, so the suppression set covers every id the rack can hold.
        let familyClickIDs = Set(myClicks.filter { $0.category == .family && $0.state == .active }
            .map(\.clickID))
        // C29 — A PUBLISH DESTINATION REQUIRES THE PHOTOGRAPHER RIGHT (`can_capture`), the same predicate
        // `entitled` (the recognition universe) applies two lines up. Without it the Light Table offered a
        // band for every streaming-enabled Click the account merely BELONGS to, and a flick into one was
        // refused by the server every single time — a DEAD DESTINATION the user could arm, aim at, and never
        // publish to (Carl, 2026-07-27: "if I disable photographer rights on a Click for myself, the Click
        // still shows up as a publish target").
        //
        // NOT REDUNDANT WITH THE SERVER GATE, and neither one may lean on the other. Relinquishing
        // `can_capture` is cryptographically INERT: the account keeps the Click's group key and can still
        // seal a perfectly valid blob, so nothing in the crypto stops the publish. The RPCs are the only
        // thing that does — `authorize_stream_upload` refuses the pre-signed upload slot and
        // `publish_stream_blob` refuses the row, both on a direct `membership.can_capture` read for an
        // active member. Those gates are the actual AUTHORISATION and must never be weakened on the strength
        // of this filter; this filter is a UX guard, and its only job is to stop OFFERING a destination we
        // already know will be refused.
        let streamingRows = myClicks.filter {
            $0.canCapture && $0.streamingEnabled && $0.category != .family && $0.state == .active
        }
        let streamingClickIDs = streamingRows.map(\.clickID)
        let streamingClickRefsNeutral = streamingRows.map {
            ClickRef(clickID: $0.clickID, name: Self.neutralChipName)
        }

        // (3) Resolve premises per Click and partition into APPLICABLE vs out-of-scope. A premises read
        //     FAILURE is load-bearing for safety: we then CANNOT tell "this Click genuinely has no
        //     premises (unrestricted)" from "this Click's premises failed to load." The ONLY safe rule
        //     is fail-CLOSED — treat NO Click as applicable (decrypt nothing) and surface the distinct
        //     `.premisesUnavailable` state. An empty map alone could NOT carry that, because an empty
        //     map reads as "every Click is unrestricted ⇒ applicable everywhere" — the exact fail-OPEN
        //     bug a school Click (real polygon) would hit. So we thread the failure as a flag.
        let premisesByClick: [UUID: [PremisesRow]]
        let premisesReadFailed: Bool
        do {
            let rows = try await premises.listMyPremises()
            premisesByClick = Dictionary(grouping: rows, by: { $0.clickID })
            premisesReadFailed = false
        } catch {
            // Fail-closed: we cannot prove ANY Click's scope, so none is applicable this pass. The next
            // successful premises read re-applies the eligible Clicks. Log once (privacy-safe — no value).
            Self.log.error(
                "listMyPremises failed (fail-closed: ALL Clicks unapplicable this pass; .premisesUnavailable): \(String(describing: error), privacy: .public)")
            premisesByClick = [:]
            premisesReadFailed = true
        }

        // At least one entitled Click is premises-gated iff some entitled Click has premises rows — which
        // tells the camera whether to ask for location at all (spec §5.2). On a read FAILURE we cannot
        // know, so we conservatively report location IS needed (the safe-direction default): the camera
        // keeps location armed so the next pass can re-scope, and the user isn't silently left without it.
        //
        // Deliberately keyed on ENTITLED, not on every active Click: location is armed for RECOGNITION,
        // and an account with no capture right anywhere has no recognition to scope, so it is never
        // prompted for location just to prettify a hub grouping (§5.2 — the all-unrestricted user is
        // never prompted either). The cost is honest and visible: with no fix, that account's PLACED
        // Clicks resolve `.locationUnavailable` ("we can't check your places right now") rather than
        // naming a place. Its UNRESTRICTED Clicks need no fix and resolve correctly either way.
        let locationNeeded = premisesReadFailed
            || entitled.contains { !(premisesByClick[$0.clickID] ?? []).isEmpty }

        // Fix the coordinate + evaluation instant ONCE so the recognition scope and the hub PLACEMENTS
        // (item #3) agree on the same fix — a Click "here" for recognition is "Here" in the hub.
        let coordinate = location.currentCoordinate()
        let evalNow = now()

        // ITEM #3: a closure that resolves the hub placements over EVERY active non-family Click (not just
        // capturable ones), given the recognition-side signals known at the call site. Defined once here so
        // each return point carries placements consistent with what it knows (contributing/orphaned). The
        // geo half (here/elsewhere + premises label) is pure on-device correlation over `premisesByClick`;
        // no new server read, and the device location never leaves the device.
        let activeNonFamily = myClicks.filter { $0.category != .family && $0.state == .active }
        let placements: (_ contributing: Set<UUID>, _ orphaned: Set<UUID>) -> [ClickPlacement] = {
            contributing, orphaned in
            Self.resolvePlacements(
                activeNonFamily: activeNonFamily,
                premisesByClick: premisesByClick,
                premisesReadFailed: premisesReadFailed,
                coordinate: coordinate,
                now: evalNow,
                mutedClickIDs: mutedClickIDs,
                contributingClickIDs: contributing,
                orphanedClickIDs: orphaned)
        }

        // (3b) No Click I can CAPTURE under ⇒ nothing to recognise ⇒ fail-closed empty roster. Placed here,
        //      BELOW the premises read, so the snapshot still carries this account's hub placements: a
        //      non-photographer (a parent who joined a class Click authenticated-only, with no capture
        //      right anywhere) still has Clicks in the hub and still deserves to see WHERE each one
        //      applies. Nothing decrypted, so there is no contributing/orphaned signal to refine with.
        //      `streamingClickIDs`/`streamingClickRefs` stay EMPTY deliberately: those drive the Light
        //      Table's publish bands, which only exist behind a capture right this account does not have.
        //      Since C29 that is also structurally true — `streamingRows` filters on `can_capture`, so an
        //      account with an empty `entitled` set computes an empty destination list anyway. The explicit
        //      omission stays as the second belt.
        guard !entitled.isEmpty else {
            return RosterSnapshot(roster: [], outcome: .noCaptureClick, locationNeeded: locationNeeded,
                                  clickPlacements: placements([], []))
        }

        let resolved = Self.resolveScope(
            entitled: entitled,
            premisesByClick: premisesByClick,
            premisesReadFailed: premisesReadFailed,
            coordinate: coordinate,
            now: evalNow)

        // SESSION-ONLY MUTE (My Clicks hub eye-off): drop every muted Click from the applicable set
        // BEFORE the decrypt/union, so a muted Click contributes no people to the recognition roster —
        // its people fall to obscured for the session, exactly as a non-applicable Click would. This is
        // not a crypto change (the decrypt boundary is untouched); it is the same applicable-filter the
        // premises gate uses, with one more predicate. Muting all applicable Clicks empties the set and
        // reads as `.outOfPremises` below — the honest "nobody is recognised here right now" state.
        let scope = mutedClickIDs.isEmpty
            ? resolved
            : ScopeResolution(applicable: resolved.applicable.filter { !mutedClickIDs.contains($0.clickID) })

        guard !scope.applicable.isEmpty else {
            // I have entitled Clicks, but none apply here. Three honest, distinct states:
            //   * the premises read FAILED ⇒ we can't check the places ⇒ `.premisesUnavailable`;
            //   * the read succeeded, location IS needed, but iOS "Precise Location" is OFF ⇒ the
            //     coarse (~km) fix can never match a house-sized geofence regardless of where we
            //     actually are ⇒ `.preciseLocationOff` (tell the user the real cause + the fix);
            //   * otherwise the read succeeded but the place is wrong (all premises-gated + outside,
            //     or no fix yet) ⇒ `.outOfPremises`.
            let outcome: RosterOutcome
            if premisesReadFailed {
                outcome = .premisesUnavailable
            } else if locationNeeded && location.hasReducedAccuracy {
                outcome = .preciseLocationOff
            } else {
                outcome = .outOfPremises
            }
            // ITEM #3: still carry placements so the hub can group/label even when NOTHING applies here
            // (every Click dormant/elsewhere). Nothing decrypted, so no contributing/orphaned signal yet.
            return RosterSnapshot(roster: [], outcome: outcome, locationNeeded: locationNeeded,
                                  streamingClickIDs: streamingClickIDs,
                                  streamingClickRefs: streamingClickRefsNeutral,
                                  clickPlacements: placements([], []))
        }

        // (4) Decrypt + union the applicable Clicks. Each decrypt is fail-closed PER CLICK; the
        //     merge de-dups by personID at the slot level (§4.2). The Click NAME is E2EE at rest
        //     (migration 0023): it is no longer on the wire as plaintext, so it is decrypted on-device
        //     here with the held group key (the same key that decrypts the roster). A name that won't
        //     decrypt falls back to the neutral chip label — the photographer holds the group key for
        //     a Click they can capture under, so this is normally a clean decrypt.
        var perClick: [RosterUnion.ClickContribution] = []
        var clickNameByID: [UUID: String] = [:]
        // LT-3 fix (device, build 1116): the set of applicable Clicks whose roster decrypt SUCCEEDED this
        // pass (threw nothing). The snapshot's `contributing` payload is built from this set, NOT from
        // `merged.contributingClickIDs` (which `RosterUnion.merge` populates only for Clicks with ≥1
        // recognized person) and NOT from the whole `scope.applicable` (which would include Clicks whose
        // decrypt THREW and contributed nothing recognizable). A freshly-created Click decrypts cleanly
        // but yields zero people, so the merge dropped it — the LT-3 device log showed
        // `refreshRoster.unionResult.newClickInUnion:false` despite `newClickInMembership:true` +
        // `newClickInCache:true`, which cascaded into the Light Table picker dropping the band. Tracking
        // the decrypt-OK set here includes the 0-people new Click (ADR-0014: the recognition context is
        // the applicable `can_capture` Clicks that framed the shot) while keeping a genuinely failed
        // decrypt out of the chip (the survivor-stands contract `test_union_oneClickFails_…` encodes).
        var decryptedOKClickIDs: Set<UUID> = []
        var anyDecryptFailed = false
        var anyDecryptSucceeded = false
        // FAIL-LOUD (#457): the running union of every Click's undecryptable persons. Reconciled against
        // the merged recognition roster below — a person undecryptable in one Click but decryptable in
        // another is being recognised, so is subtracted out before the snapshot carries it.
        var undecryptableUnion: Set<UUID> = []
        // FAIL-LOUD (ADR-0019 Option D, #495): the applicable Click ids whose decrypt reported NO held
        // group-key version despite having opted-in rows — the lost-device-identity-key orphan. Carried
        // independently of `outcome`; one orphaned Click never blocks recognition from the survivors.
        var orphanedClickIDs: Set<UUID> = []
        let rowByClick = Dictionary(entitled.map { ($0.clickID, $0) },
                                    uniquingKeysWith: { first, _ in first })
        for click in scope.applicable {
            // Resolve the chip name: the family-Click fixed local string, else the decrypted name,
            // else the neutral fallback. Done before the roster decrypt so the name is available even
            // if a per-Click roster decrypt yields no people.
            let resolvedName = await chipName(for: click, rowByClick: rowByClick)
            clickNameByID[click.clickID] = resolvedName
            do {
                let decrypted = try await crypto.decryptRoster(clickID: click.clickID)
                anyDecryptSucceeded = true
                decryptedOKClickIDs.insert(click.clickID)
                undecryptableUnion.formUnion(decrypted.undecryptablePersonIDs)
                // ADR-0019 Option D (#495): a Click with opted-in rows we hold NO group key for is
                // orphaned this device — flag it for the loud banner. INDEPENDENT of recognition: the
                // decrypt itself "succeeded" (it threw nothing; it simply found no held version), so the
                // survivors' union is untouched and `outcome` can still be `.ready`.
                if decrypted.groupKeyUnavailable { orphanedClickIDs.insert(click.clickID) }
                perClick.append(RosterUnion.ClickContribution(
                    clickID: click.clickID,
                    name: resolvedName,
                    roster: decrypted.roster))
            } catch {
                anyDecryptFailed = true
                // Per-Click fail-closed: log loudly (privacy-safe — no key/plaintext bytes), drop
                // only this Click; the union of the survivors is still correct and safe.
                Self.log.error(
                    "decryptRoster failed for one Click (dropped from union; survivors stand): \(String(describing: error), privacy: .public)")
            }
        }

        // EVERY applicable Click failed to decrypt -> genuine fault (or the simulator's software-key
        // unwrap failure) -> fail-closed `.decryptFailed`. This IS a decrypt-boundary shortfall when at least
        // one applicable Click actually threw (the cold-start key race: the group key hadn't arrived yet), so
        // the snapshot carries `hadDecryptShortfall` and the viewfinder schedules a bounded auto-retry. The
        // `!anyDecryptFailed` branch is `.emptyRoster` (no Click threw — every applicable one was muted/empty),
        // which is NOT a shortfall and must not retry.
        if !anyDecryptSucceeded {
            // ITEM #3: carry placements (nobody contributed; orphaned set is known). Built directly so the
            // orphaned set + placements ride through (the `.empty(...)` factory carries neither).
            return RosterSnapshot(roster: [],
                                  outcome: anyDecryptFailed ? .decryptFailed : .emptyRoster,
                                  locationNeeded: locationNeeded,
                                  orphanedClickIDs: orphanedClickIDs,
                                  streamingClickIDs: streamingClickIDs,
                                  streamingClickRefs: streamingClickRefsNeutral,
                                  hadDecryptShortfall: anyDecryptFailed,
                                  clickPlacements: placements([], orphanedClickIDs))
        }

        // (5) Merge + reconstruct. The merge yields one [personID: [Data]] de-duped by person, plus
        //     the set of Clicks that actually contributed at least one person (the chip).
        let merged = RosterUnion.merge(perClick)

        // FAIL-LOUD (#457): the FINAL undecryptable set = the cross-Click union MINUS anyone present in
        // the merged recognition roster. Rationale: a person undecryptable in Click A but decryptable in
        // Click B IS being recognised here, so flagging them would be a false alarm. Only persons who
        // decrypted NOWHERE survive — they will be obscured like a stranger, and that is exactly what the
        // banner needs to say out loud. Computed independently of `outcome`, so a `.ready` snapshot can
        // still carry it.
        let undecryptableFinal = undecryptableUnion.subtracting(merged.roster.keys)

        guard !merged.roster.isEmpty else {
            // Applicable Clicks decrypted but nobody is opted in to any of them. ADR-0019 Option D
            // (#495): if the ONLY applicable Click(s) are orphaned (rows on the wire but no held key),
            // the roster is empty for the SAME reason "nobody opted in" produces an empty roster — so
            // we still carry `orphanedClickIDs` here, INDEPENDENT of the `.emptyRoster` outcome, so the
            // loud D banner fires instead of the silent "no one's in your Clicks yet" being the only
            // signal. Built directly (the `.empty(...)` factory carries no orphan set).
            return RosterSnapshot(roster: [], outcome: .emptyRoster, locationNeeded: locationNeeded,
                                  orphanedClickIDs: orphanedClickIDs,
                                  streamingClickIDs: streamingClickIDs,
                                  streamingClickRefs: streamingClickRefsNeutral,
                                  // ITEM #3: nobody merged ⇒ no contributing Click; carry placements so the
                                  // hub still groups/labels (each applicable Click reads `.hereNoRoster`).
                                  clickPlacements: placements([], orphanedClickIDs))
        }

        // #473: re-source names from the durable server store BEFORE reading the cache, so a reinstall
        // (which wipes the local roster) still labels the viewfinder + people list. Fail-soft inside
        // `refresh()` — a transport blip keeps the last-good cache, never blanks names.
        await names.refresh()
        let nameByID = names.nameByID()
        let roster: [EnrolledPerson] = merged.roster.compactMap { personID, blobs -> EnrolledPerson? in
            let person = Self.reconstruct(personID: personID, name: nameByID[personID], blobs: blobs)
            return person.captures.isEmpty ? nil : person
        }
        // A non-empty merge could still reconstruct to zero usable people if EVERY person's blobs
        // were malformed (a contract violation) — report fail-closed rather than a lying `.ready`.
        guard !roster.isEmpty else {
            // ITEM #3: carry placements (the decrypt succeeded, so contributing reflects who merged;
            // orphaned known). Built directly so both ride through the fail-closed return.
            return RosterSnapshot(roster: [], outcome: .decryptFailed, locationNeeded: locationNeeded,
                                  orphanedClickIDs: orphanedClickIDs,
                                  streamingClickIDs: streamingClickIDs,
                                  streamingClickRefs: streamingClickRefsNeutral,
                                  clickPlacements: placements(Set(merged.contributingClickIDs), orphanedClickIDs))
        }

        // LT-3 fix (device, build 1116): the snapshot's `contributing` payload is the RECOGNITION CONTEXT —
        // the applicable `can_capture` Clicks that framed the shot (ADR-0014: "the full set of opaque Click
        // UUIDs that contributed the recognition context") — restricted to the Clicks whose roster decrypt
        // SUCCEEDED this pass. It is NOT `merged.contributingClickIDs` (which `RosterUnion.merge` populates
        // only for Clicks with ≥1 recognized person): a freshly-created Click decrypts cleanly but yields
        // zero people, so the merge dropped it — the device log showed
        // `refreshRoster.unionResult.newClickInUnion:false` with `contributingCount:4` despite
        // `newClickInMembership:true` + `newClickInCache:true`. That exclusion cascaded from here into
        // `ViewfinderModel.contributingClicks` (the viewfinder chip) AND `reviewQueue.contributingClickIDs`
        // (the provenance stamp frozen onto every captured `LightTableFrame`), so the new Click never
        // appeared as a Publish band in the Light Table Streaming picker (`validBands.build` reported
        // `newClickInMembership:true` but `newClickInFrameContributing:false`). Building `contributing`
        // from `decryptedOKClickIDs` makes the 0-people new Click appear in the chip AND the frame stamp
        // AND the picker, while keeping a genuinely failed decrypt out (the survivor-stands contract).
        // The hub's Here/Elsewhere PLACEMENTS below still use `merged.contributingClickIDs`: the
        // `.recognisingHere` (has people + at premises) vs `.hereNoRoster` (applicable + at premises, no
        // people) distinction is people-based and must stay on the merge, so a 0-people new Click reads
        // `.hereNoRoster`, not a false `.recognisingHere`.
        let contributing = scope.applicable
            .filter { decryptedOKClickIDs.contains($0.clickID) }
            .map { click in
                ClickRef(clickID: click.clickID, name: clickNameByID[click.clickID] ?? Self.neutralChipName)
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let streamingClickRefs = streamingClickIDs.map { clickID in
            ClickRef(clickID: clickID,
                     name: clickNameByID[clickID] ?? nameByID[clickID] ?? Self.neutralChipName)
        }
        // COLD-START SELF-HEAL: recognition is live (`.ready`), but if SOME applicable Click still failed to
        // decrypt this pass (`anyDecryptFailed`), a peer Click dropped out of the union — almost always its
        // group key hadn't finished downloading/unwrapping yet on a cold start. Carry the shortfall so the
        // viewfinder schedules a bounded auto-retry: a later pass, once the key has landed, decrypts it cleanly
        // and folds it back in. The recognition roster here is correct and safe in the meantime (the dropped
        // Click's people are simply obscured until a retry succeeds) — this only flags that a retry is worth it.
        return RosterSnapshot(roster: roster, outcome: .ready(contributing: contributing),
                              locationNeeded: locationNeeded,
                              undecryptablePersonIDs: undecryptableFinal,
                              orphanedClickIDs: orphanedClickIDs,
                              familyClickIDs: familyClickIDs,
                              streamingClickIDs: streamingClickIDs,
                              streamingClickRefs: streamingClickRefs,
                              hadDecryptShortfall: anyDecryptFailed,
                              // ITEM #3: the placements behind the My Clicks hub's Here/Elsewhere sections,
                              // refined by who actually contributed + which Clicks are orphaned.
                              clickPlacements: placements(Set(merged.contributingClickIDs), orphanedClickIDs))
    }

    /// Family-only emergency capture when membership RPCs fail and no hub snapshot backs the list
    /// (docs/protocol/clicks-hub-offline-sync.md). Uses the local RosterStore templates only — no
    /// school/peer Clicks, no server roster ciphertext.
    private func familyEmergencySnapshot(accountID: UUID,
                                         mutedClickIDs: Set<UUID>) -> RosterSnapshot? {
        guard let homeClickID = homeClick.homeClickID(forAccount: accountID) else { return nil }
        guard !mutedClickIDs.contains(homeClickID) else { return nil }
        let roster = localRoster()
        guard !roster.isEmpty else { return nil }
        Self.log.notice(
            "listMyClicks failed with no hub snapshot — family-only emergency roster from local store")
        let familyRef = ClickRef(clickID: homeClickID, name: ClicksListModel.familyClickDisplayName)
        return RosterSnapshot(
            roster: roster,
            outcome: .ready(contributing: [familyRef]),
            familyClickIDs: [homeClickID],
            streamingClickIDs: [],
            streamingClickRefs: [])
    }

    /// The neutral chip label for a Click whose name could not be decrypted (fail-closed on the name,
    /// never a leaked placeholder). The Click still contributes to recognition; only its NAME is
    /// withheld from the chip when the group key isn't held — which for an entitled photographer is
    /// the rare case (they hold the key for a Click they capture under).
    static let neutralChipName = "Your Click"

    /// Resolve the chip name for one applicable Click: the family-Click fixed local string, else the
    /// SERVER-VISIBLE name when the Click has one (migration 0134), else the decrypted name (E2EE at
    /// rest under the group key, migration 0023), else the neutral fallback. Fail-closed on the name —
    /// a Click whose name won't resolve shows the neutral label, never a server placeholder.
    ///
    /// The readable name comes first because ADR-0063 §3.6 makes it the Click's name wherever it
    /// exists, on every surface, and the viewfinder chip is one of them. Note this does NOT weaken the
    /// fail-closed posture: the neutral label is still what a Click shows when neither name resolves,
    /// and `click.name` (which may still hold a pre-0023 plaintext) is never read here.
    private func chipName(for click: MyClickRow, rowByClick: [UUID: MyClickRow]) async -> String {
        if click.category == .family { return ClicksListModel.familyClickDisplayName }
        let row = rowByClick[click.clickID] ?? click
        if row.nameServerVisibleIsSet,
           let published = row.nameServerVisible?.trimmingCharacters(in: .whitespacesAndNewlines),
           !published.isEmpty {
            return published
        }
        let bytes = row.nameCiphertextBase64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        if let name = try? await clickNames.openClickName(bytes, forClick: click.clickID),
           let trimmed = Optional(name.trimmingCharacters(in: .whitespacesAndNewlines)), !trimmed.isEmpty {
            return trimmed
        }
        return Self.neutralChipName
    }

    // MARK: - Scope resolution (pure; spec §3 step 3 / §5)

    /// The applicable-Click set after premises + location scoping. `applicable` is the subset of
    /// entitled Clicks that contribute here; the rest are out-of-scope. Carried as `MyClickRow`s so
    /// the decrypt loop has the name for the chip. (Not `Equatable`: `MyClickRow` is a wire DTO and
    /// the resolver is tested by asserting on the applicable ids, not by value-comparing the struct.)
    struct ScopeResolution {
        let applicable: [MyClickRow]
    }

    /// Partition the entitled Clicks into APPLICABLE vs out-of-scope (PURE — the sim-testable core
    /// of the location gate, spec §10). Rules (spec §3 step 3):
    ///   * if `premisesReadFailed`, NO Click is applicable — fail-CLOSED. With the read failed we
    ///     cannot distinguish a genuinely unrestricted Click (no premises) from one whose premises
    ///     simply failed to load, so we decrypt nothing rather than risk recognising a school Click's
    ///     roster off-premises. The caller maps the empty set to the distinct `.premisesUnavailable`
    ///     state, which re-applies on the next successful read (spec §9/§13);
    ///   * else, a Click with NO premises rows is ALWAYS applicable (unrestricted, warned, always-on);
    ///   * a Click WITH premises is applicable iff `coordinate` is inside one of its active polygons
    ///     (point-in-polygon, union across that Click's polygons, event-window honoured);
    ///   * if `coordinate` is `nil` (location unavailable — denied, restricted, or no fix), a
    ///     premises-gated Click is NOT applicable (fail-closed; never assumed inside), while a
    ///     no-premises Click STILL is (it needs no location).
    static func resolveScope(entitled: [MyClickRow],
                             premisesByClick: [UUID: [PremisesRow]],
                             premisesReadFailed: Bool,
                             coordinate: GeoCoordinate?,
                             now: Date) -> ScopeResolution {
        // Fail-closed on a premises read failure: prove-nothing ⇒ apply-nothing. The empty map alone
        // could NOT express this — an entitled Click absent from the map reads as "unrestricted ⇒
        // applicable," which is the fail-OPEN bug. The flag overrides that, unconditionally.
        guard !premisesReadFailed else { return ScopeResolution(applicable: []) }
        let applicable = entitled.filter { click in
            let rows = premisesByClick[click.clickID] ?? []
            if rows.isEmpty {
                // No premises ⇒ unrestricted ⇒ always applicable (the always-on, warned case).
                return true
            }
            // Has premises ⇒ needs a fix inside an active polygon. No fix ⇒ fail-closed out.
            guard let coordinate else { return false }
            return PremisesEvaluator.isInScope(coordinate: coordinate, premises: rows, now: now)
        }
        return ScopeResolution(applicable: applicable)
    }

    /// Compute the per-Click PLACEMENT for the My Clicks hub (item #3) — PURE, fully unit-testable, the
    /// same on-device geo correlation the recognition union runs, projected onto EVERY active non-family
    /// Click (not just the capturable ones — a member without photographer rights is still shown where their
    /// Clicks apply).
    ///
    /// For each active non-family Click:
    ///   * UNRESTRICTED (no premises rows) ⇒ always "Here" by place ("Anywhere", the warned case). Then
    ///     refine by mute / contribution / orphan below.
    ///   * PLACED, read FAILED ⇒ `locationUnavailable` (we can't check the places this pass), no label.
    ///   * PLACED, inside an active polygon now ⇒ "Here" by place (label = the matched premises, or nil
    ///     when that premises is UNNAMED — inside an unnamed place is still HERE, just without a pin;
    ///     AN10). Refine by the recognition-side signals below.
    ///   * PLACED, NOT inside (or no fix) ⇒ `outOfPremises` (a fix existed but we're outside) vs
    ///     `locationUnavailable` (no fix at all), with a representative place label so the row says WHERE.
    ///
    /// The "Here"-by-place cases are then refined by the recognition-side signals:
    ///   * id in `orphanedClickIDs` ⇒ `.orphaned` (rows on the wire, no held key — a crypto cause);
    ///   * id in `mutedClickIDs`    ⇒ `.mutedHere` (the user's eye-off choice; stays Here, shown muted);
    ///   * id in `contributingClickIDs` ⇒ `.recognisingHere` (it put at least one person in the union);
    ///   * otherwise                ⇒ `.hereNoRoster` (geo-eligible but nobody opted in / no roster held).
    /// An out-of-place Click that is muted is still reported `outOfPremises` (place dominates — muting an
    /// elsewhere Click changes nothing the user can see here).
    static func resolvePlacements(activeNonFamily: [MyClickRow],
                                  premisesByClick: [UUID: [PremisesRow]],
                                  premisesReadFailed: Bool,
                                  coordinate: GeoCoordinate?,
                                  now: Date,
                                  mutedClickIDs: Set<UUID>,
                                  contributingClickIDs: Set<UUID>,
                                  orphanedClickIDs: Set<UUID>) -> [ClickPlacement] {
        activeNonFamily.map { click in
            let rows = premisesByClick[click.clickID] ?? []
            let isUnrestricted = rows.isEmpty && !premisesReadFailed

            // 1) PLACEMENT BY GEO — is this Click "here" by place right now, and what label does the row show?
            let hereByPlace: Bool
            let label: String?
            if premisesReadFailed {
                // Can't prove any Click's scope this pass — placed Clicks are dormant, unrestricted ones
                // can't be distinguished from placed (an empty map reads as "unrestricted"), so treat ALL
                // as location-unavailable dormant. No label (the read that carries labels failed).
                hereByPlace = false
                label = nil
            } else if rows.isEmpty {
                // Unrestricted, always-on ⇒ here by place. No premises label (the "Anywhere" marker stands).
                hereByPlace = true
                label = nil
            } else if let coordinate {
                // We have a fix — is it inside an active polygon? The GEOMETRY match alone decides "here";
                // the label is display-only. AN10: an UNNAMED premises match is still a match (here, label
                // nil). It used to collapse into the dormant branch below — because the label-returning
                // helper reported nil both for "inside a blank-labelled premises" AND for "inside nothing" —
                // so a Click actively recognising you at an unnamed place was misread as `.outOfPremises`
                // and its `.recognisingHere` state (the AN10 placement) was never produced. Split the two:
                // insideness governs `hereByPlace`, the optional label is just the pin.
                let match = activePremisesMatch(coordinate: coordinate, premises: rows, now: now)
                hereByPlace = match.isInside
                label = match.isInside ? match.label
                                       : representativePremisesLabel(premises: rows, now: now)
            } else {
                // No fix at all (placed, but no coordinate this pass) ⇒ dormant. Show a representative place
                // label so the row can say WHERE it would light up (first active/permanent premises, else
                // the first row). Reason resolves to `.locationUnavailable` below (coordinate == nil).
                hereByPlace = false
                label = representativePremisesLabel(premises: rows, now: now)
            }

            // 2) REASON — refine the here-by-place cases by the recognition-side signals; classify the
            //    dormant cases as out-of-premises vs location-unavailable.
            let reason: ClickPlacementReason
            if hereByPlace {
                if orphanedClickIDs.contains(click.clickID) {
                    reason = .orphaned
                } else if mutedClickIDs.contains(click.clickID) {
                    reason = .mutedHere
                } else if contributingClickIDs.contains(click.clickID) {
                    reason = .recognisingHere
                } else {
                    reason = .hereNoRoster
                }
            } else if premisesReadFailed || coordinate == nil {
                // No fix (or the read failed) ⇒ we can't check the places ⇒ location-unavailable.
                reason = .locationUnavailable
            } else {
                // A fix existed and we're simply outside the fence ⇒ the honest "wrong place" state.
                reason = .outOfPremises
            }

            return ClickPlacement(clickID: click.clickID, reason: reason,
                                  premisesLabel: label, isUnrestricted: isUnrestricted)
        }
    }

    /// Whether the coordinate is inside the FIRST active polygon (event-window honoured) — the geometric
    /// "here" test — AND, separately, that matched premises' display label (nil when the premises' own
    /// label is blank/whitespace). The two facts are DELIBERATELY split: `isInside` governs placement
    /// ("here" vs dormant); `label` is display-only (the pin). AN10 — inside an UNNAMED premises returns
    /// `(true, nil)`, no longer indistinguishable from `(false, nil)` ("inside nothing"), so a live
    /// recognition state at an unnamed place survives to the hub instead of being misread as out-of-place.
    /// Pure; mirrors `PremisesEvaluator`'s per-row active + inside test.
    static func activePremisesMatch(coordinate: GeoCoordinate, premises: [PremisesRow], now: Date)
        -> (isInside: Bool, label: String?) {
        for row in premises {
            if row.kind == .event, !PremisesEvaluator.isEventActive(row, now: now) { continue }
            if PremisesEvaluator.isInside(coordinate: coordinate, polygon: row.polygon) {
                let trimmed = row.label.trimmingCharacters(in: .whitespacesAndNewlines)
                return (true, trimmed.isEmpty ? nil : trimmed)
            }
        }
        return (false, nil)
    }

    /// A representative place label for a PLACED-but-dormant Click, so the hub row can name WHERE it would
    /// light up: prefer the first ACTIVE premises (a permanent one, or an event inside its window now),
    /// else the first premises row's label. Pure; nil when no row carries a usable label.
    static func representativePremisesLabel(premises: [PremisesRow], now: Date) -> String? {
        let active = premises.first { $0.kind == .permanent || PremisesEvaluator.isEventActive($0, now: now) }
        let chosen = active ?? premises.first
        let trimmed = chosen?.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// A neutral placeholder name for a person the decrypted roster names by id but the local roster
    /// has not (a freshly-synced member). Founder-voice plain language; never a blank.
    static let unknownNamePlaceholder = "Someone in your Click"

    /// Rebuild one `EnrolledPerson` from the decrypted blobs. Each 2048-byte blob becomes an
    /// `Embedding(blob:)` wrapped as a bare, non-corrected, non-occluding `QualityCapture` carrying
    /// the legacy-pose sentinel + unknown score — the same neutral shape the local roster's
    /// unlabelled-template migration uses, so the `Matcher` scores them on the base bar unchanged. A
    /// blob that is not exactly 2048 bytes is skipped (defensive — `Embedding(blob:)` throws on a
    /// wrong length; on a privacy path we drop the bad slot rather than crash).
    ///
    /// `static` (was an instance method) so the "My Family" reinstall path — `OwnerFamilyRoster`
    /// below — reuses the EXACT blob→`QualityCapture` reconstruction the recognition union uses,
    /// with NO duplication of the per-slot decode. It reads only static collaborators (`Self.log`,
    /// `Embedding`, the sentinels, the placeholder), so it needs no instance state.
    static func reconstruct(personID: UUID, name: String?, blobs: [Data]) -> EnrolledPerson {
        let captures: [QualityCapture] = blobs.compactMap { blob in
            guard let embedding = try? Embedding(blob: blob) else {
                Self.log.error(
                    "Skipping a roster template of wrong length \(blob.count, privacy: .public) (expected \(Embedding.byteLength, privacy: .public)) — fail-closed, that slot is not recognised")
                return nil
            }
            return QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                                  embedding: embedding,
                                  score: -1, yaw: 0, pitch: 0,
                                  capturedAt: QualityCapture.unknownCapturedAt)
        }
        let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? Self.unknownNamePlaceholder
        return EnrolledPerson(id: personID, name: resolvedName, captures: captures)
    }
}

/// #473 (captures half) — rebuild the OWNER's family persons WITH their captures from the SERVER, so a
/// reinstall (which wipes the local roster) brings back the full "My Family" detail — name AND capture
/// count — with NO re-enrol. This is the capture-level companion to `ServerBackedNameSource` (which
/// rebuilds only NAMES): the owner holds their own family Click's group key, so the per-person embedding
/// blobs decrypt locally and `BackendRosterProvider.reconstruct` turns each blob into a legacy-pose
/// `QualityCapture` (score "--" after a reinstall — honest, the local quality detail is genuinely gone).
///
/// ## Display-only — recognition is untouched
///
/// The map this returns feeds the "My Family" LIST DISPLAY only (`RosterListView`). The camera's
/// recognition roster comes EXCLUSIVELY from `BackendRosterProvider.currentRoster` (the premises-scoped
/// union); nothing here changes what the camera recognises. It reuses the SAME decrypt seam
/// (`RosterDecrypting.decryptRoster`) and the SAME `reconstruct` reconstruction, so there is no second,
/// divergent code path for the blobs.
///
/// ## Fail-soft (the load-bearing contract here)
///
/// Every failure — not signed in, no family Click, the membership read throwing, the roster decrypt
/// throwing — returns an EMPTY map. The caller then keeps its current cloud-only "synced · recognised
/// here" state for those persons (the row-survival half of #473): never a blank list, never a crash. The
/// decrypt itself is fail-CLOSED per the `RosterDecrypting` contract — a person whose roster won't open
/// is simply absent from `.roster`, so they fall back to the synced/empty treatment, never a wrong
/// identity. The owner normally holds the family group key, so in the common case the decrypt succeeds.
enum OwnerFamilyRoster {
    private static let log = Logger(subsystem: "camera.myclick", category: "OwnerFamilyRoster")

    /// The owner's family persons reconstructed WITH captures from the server, keyed by person id.
    /// Resolves the family Click (the entitled Click whose `category == .family`) from `listMyClicks()`,
    /// decrypts its roster with the held group key, and reconstructs each person's embedding blobs into an
    /// `EnrolledPerson` carrying real `QualityCapture`s (count correct; score "--" post-reinstall). The
    /// `name` is the reconstruction placeholder — the caller overlays the durable `ServerBackedNameSource`
    /// name on top — so this method is purely about the CAPTURES surviving. Returns `[:]` on ANY failure
    /// (fail-soft); a person absent from the decrypted roster (fail-closed) is simply not in the map.
    ///
    /// Seams default to the shared backend (`Backend.api` for the membership list, `Backend.crypto` for
    /// the per-Click decrypt) and are injectable for tests/rigs.
    static func reconstructedFamilyPersons(
        memberships: MembershipListing = Backend.api,
        crypto: RosterDecrypting = Backend.crypto
    ) async -> [UUID: EnrolledPerson] {
        // Resolve the family Click id — the entitled Click whose category is `.family`. The id is
        // location-independent (no premises gate here: this is the My Family LIST, not the camera's
        // premises-scoped recognition union), so we keep ANY active membership, not just `can_capture`.
        let myClicks: [MyClickRow]
        do {
            myClicks = try await memberships.listMyClicks()
        } catch {
            // Fail-soft: keep the caller's current cloud-only state. Privacy-safe log (no name/key bytes).
            log.error(
                "listMyClicks failed for My Family capture rebuild (keeping cloud-only state): \(String(describing: error), privacy: .public)")
            return [:]
        }
        guard let familyClickID = myClicks.first(where: {
            $0.category == .family && $0.state == .active
        })?.clickID else {
            // No active family Click to source from — nothing to rebuild (e.g. a school-only account).
            return [:]
        }

        // Decrypt the family roster with the held group key. The owner holds their own family Click's
        // key, so this normally succeeds; a throw is fail-soft (empty map), a per-person decrypt miss is
        // fail-closed (that person is absent from `.roster`, so absent from the map → caller keeps them
        // in the synced/empty state, never a wrong identity).
        let decrypted: DecryptedRoster
        do {
            decrypted = try await crypto.decryptRoster(clickID: familyClickID)
        } catch {
            log.error(
                "decryptRoster failed for My Family capture rebuild (keeping cloud-only state): \(String(describing: error), privacy: .public)")
            return [:]
        }

        // Reconstruct each person's blobs into an `EnrolledPerson` with real captures — the SAME
        // `reconstruct` the recognition union uses (no duplicated blob→QualityCapture decode). The name is
        // left to the reconstruction placeholder; the caller overlays the durable server name. A person
        // whose every blob is malformed reconstructs to zero captures and is dropped, so the map only ever
        // carries persons with at least one real capture (the caller's "real count vs synced" pivot).
        var result: [UUID: EnrolledPerson] = [:]
        for (personID, blobs) in decrypted.roster {
            let person = BackendRosterProvider.reconstruct(personID: personID, name: nil, blobs: blobs)
            if !person.captures.isEmpty { result[personID] = person }
        }
        return result
    }
}
