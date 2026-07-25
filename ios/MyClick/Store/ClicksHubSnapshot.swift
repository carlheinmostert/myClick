import Foundation

/// The persisted Clicks Hub bundle — everything the hub list and offline capture context need
/// (investigation handover 2026-07-05). Ciphertext is stored as received from the server; decrypted
/// display names are the same strings already held in memory today.
struct ClicksHubSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    /// Offline tolerance window after a successful sync (handover §6.5).
    static let toleranceInterval: TimeInterval = 24 * 3600

    var schemaVersion: Int
    var accountID: UUID
    var fetchedAt: Date
    /// Opaque revision stamp — populated from `get_my_clicks_hub_revision` when available; until then
    /// a client-side digest of the bundle fields.
    var serverRevision: String
    var validUntil: Date

    var clicks: [MyClickRow]
    var resolvedClickNames: [UUID: String]
    var premises: [PremisesRow]
    var actionableCounts: [UUID: Int]
    var perClickCapture: [UUID: ClickCaptureCache]
    /// OWNED-PERSON IDENTITY METADATA (offline hardening, 2026-07-08): person id → display name for the
    /// account's server-owned persons, written through by `RosterAuthority.rehydrateFromServerIfNeeded`
    /// after each successful heal. Strictly NON-BIOMETRIC (an id + a name — no embeddings, no crypto
    /// material; the E2EE embedding posture is untouched). This is what lets a cold OFFLINE launch still
    /// CONFIRM the identity of a person enrolled from another device (a cloud-only person): recognition
    /// already works offline via `perClickCapture`'s roster ciphertext; this field restores the id+name
    /// half — the published roster row and the `FaceIdentityHydration` name→id heal. Like the hub list,
    /// it is stale-but-usable past the 24h window (identity metadata grants nothing by itself — the
    /// consent map below still fail-closed-gates every clear face).
    var personNames: [UUID: String]
    /// PER-CLICK DISTRIBUTION-CONSENT MAPS (offline hardening, 2026-07-08): Click id → the cached
    /// `[personID: distribute]` map from the LAST SUCCESSFUL `list_click_recognised_people` read, each
    /// entry stamped with its own `fetchedAt`. Optional so pre-field snapshots decode cleanly (older
    /// bundles simply carry none — fail-closed, nothing hydrates). UNLIKE `personNames`, an entry is
    /// TOLERANCE-GATED: it is served only within `toleranceInterval` of its stamp (see
    /// `usableDistributeConsent`); beyond that the Click reads as not-loaded and every subject obscures
    /// (fail-closed). Only a SUCCESSFUL live read may replace an entry — a failed refresh never clobbers.
    var distributeConsent: [UUID: CachedDistributeConsent]?

    init(accountID: UUID,
         fetchedAt: Date = Date(),
         serverRevision: String,
         clicks: [MyClickRow],
         resolvedClickNames: [UUID: String],
         premises: [PremisesRow],
         actionableCounts: [UUID: Int],
         perClickCapture: [UUID: ClickCaptureCache],
         personNames: [UUID: String] = [:],
         distributeConsent: [UUID: CachedDistributeConsent]? = nil) {
        self.schemaVersion = Self.currentSchemaVersion
        self.accountID = accountID
        self.fetchedAt = fetchedAt
        self.serverRevision = serverRevision
        self.validUntil = fetchedAt.addingTimeInterval(Self.toleranceInterval)
        self.clicks = clicks
        self.resolvedClickNames = resolvedClickNames
        self.premises = premises
        self.actionableCounts = actionableCounts
        self.perClickCapture = perClickCapture
        self.personNames = personNames
        self.distributeConsent = distributeConsent
    }

    var isFresh: Bool { Date() <= validUntil }

    /// True when the bundle can back the hub list or capture union (including past the 24h window —
    /// stale-but-usable per handover §6.5).
    var hasHubList: Bool { !clicks.isEmpty }

    func captureCache(for clickID: UUID) -> ClickCaptureCache? { perClickCapture[clickID] }

    /// The USABLE cached distribute/consent map for one Click — the entry from the last successful read,
    /// served ONLY within the snapshot's 24h tolerance of that read (the same freshness bar the hub's
    /// admin gate uses). Beyond tolerance (or never read) returns nil: the Click reads as NOT-LOADED and
    /// every subject fail-closed obscures — an expired consent copy is never usable, for lens OR seal.
    func usableDistributeConsent(for clickID: UUID, now: Date = Date()) -> [UUID: Bool]? {
        guard let entry = distributeConsent?[clickID], entry.isWithinTolerance(now: now) else { return nil }
        return entry.map
    }

    /// Every Click's usable (within-tolerance) consent map — the launch-hydration read that seeds the
    /// publish model's `distributeCache` as LOADED. Expired entries are silently excluded (fail-closed:
    /// those Clicks stay not-loaded; the hub's existing staleness surface covers the "why").
    func usableDistributeConsentMaps(now: Date = Date()) -> [UUID: [UUID: Bool]] {
        guard let distributeConsent else { return [:] }
        return distributeConsent.compactMapValues { $0.isWithinTolerance(now: now) ? $0.map : nil }
    }
}

/// One Click's cached distribution-consent map (`personID → distribute`), stamped with the wall-clock
/// moment of the SUCCESSFUL `list_click_recognised_people` read that produced it. The stamp is per-entry
/// (not the bundle's `fetchedAt`) because write-through updates land per Click at different times.
struct CachedDistributeConsent: Codable, Equatable, Sendable {
    var fetchedAt: Date
    var map: [UUID: Bool]

    init(fetchedAt: Date = Date(), map: [UUID: Bool]) {
        self.fetchedAt = fetchedAt
        self.map = map
    }

    /// Usable iff within the hub snapshot's standard 24h tolerance of the read that produced it.
    func isWithinTolerance(now: Date = Date()) -> Bool {
        now <= fetchedAt.addingTimeInterval(ClicksHubSnapshot.toleranceInterval)
    }
}

/// Per-Click encrypted capture artefacts cached for offline roster decrypt.
struct ClickCaptureCache: Codable, Equatable, Sendable {
    var groupKeyWraps: [CachedGroupKeyWrap]
    var rosterCiphertext: [CachedRosterCiphertextRow]
    var heldGroupKeyVersionID: UUID?

    init(groupKeyWraps: [CachedGroupKeyWrap],
         rosterCiphertext: [CachedRosterCiphertextRow],
         heldGroupKeyVersionID: UUID? = nil) {
        self.groupKeyWraps = groupKeyWraps
        self.rosterCiphertext = rosterCiphertext
        self.heldGroupKeyVersionID = heldGroupKeyVersionID
    }

    init(wraps: [GroupKeyWrapEntry], roster: [RosterCiphertextEntry]) {
        self.groupKeyWraps = wraps.map(CachedGroupKeyWrap.init(entry:))
        self.rosterCiphertext = roster.map(CachedRosterCiphertextRow.init(entry:))
        self.heldGroupKeyVersionID = wraps.map(\.groupKeyVersionID).max(by: { $0.uuidString < $1.uuidString })
    }

    func groupKeyWrapEntries() -> [GroupKeyWrapEntry] {
        groupKeyWraps.map { $0.entry() }
    }

    func rosterCiphertextEntries() -> [RosterCiphertextEntry] {
        rosterCiphertext.map { $0.entry() }
    }
}

struct CachedGroupKeyWrap: Codable, Equatable, Sendable {
    let groupKeyVersionID: UUID
    let version: Int
    let wrappedGroupKeyBase64: String

    init(entry: GroupKeyWrapEntry) {
        self.groupKeyVersionID = entry.groupKeyVersionID
        self.version = entry.version
        self.wrappedGroupKeyBase64 = entry.wrappedGroupKey.base64EncodedString()
    }

    func entry() -> GroupKeyWrapEntry {
        GroupKeyWrapEntry(
            groupKeyVersionID: groupKeyVersionID,
            version: version,
            wrappedGroupKey: Data(base64Encoded: wrappedGroupKeyBase64, options: .ignoreUnknownCharacters) ?? Data())
    }
}

struct CachedRosterCiphertextRow: Codable, Equatable, Sendable {
    let personID: UUID
    let templateIndex: Int
    let embeddingCiphertextBase64: String
    let modelVersion: String?
    let groupKeyVersionID: UUID
    let wrappedContentKeyBase64: String

    init(entry: RosterCiphertextEntry) {
        self.personID = entry.personID
        self.templateIndex = entry.templateIndex
        self.embeddingCiphertextBase64 = entry.embeddingCiphertext.base64EncodedString()
        self.modelVersion = entry.modelVersion
        self.groupKeyVersionID = entry.groupKeyVersionID
        self.wrappedContentKeyBase64 = entry.wrappedContentKey.base64EncodedString()
    }

    func entry() -> RosterCiphertextEntry {
        RosterCiphertextEntry(
            personID: personID,
            templateIndex: templateIndex,
            embeddingCiphertext: Data(base64Encoded: embeddingCiphertextBase64, options: .ignoreUnknownCharacters) ?? Data(),
            modelVersion: modelVersion,
            groupKeyVersionID: groupKeyVersionID,
            wrappedContentKey: Data(base64Encoded: wrappedContentKeyBase64, options: .ignoreUnknownCharacters) ?? Data())
    }
}
