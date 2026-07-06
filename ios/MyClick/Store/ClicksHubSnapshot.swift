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
    var personNames: [UUID: String]

    init(accountID: UUID,
         fetchedAt: Date = Date(),
         serverRevision: String,
         clicks: [MyClickRow],
         resolvedClickNames: [UUID: String],
         premises: [PremisesRow],
         actionableCounts: [UUID: Int],
         perClickCapture: [UUID: ClickCaptureCache],
         personNames: [UUID: String] = [:]) {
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
    }

    var isFresh: Bool { Date() <= validUntil }

    /// True when the bundle can back the hub list or capture union (including past the 24h window —
    /// stale-but-usable per handover §6.5).
    var hasHubList: Bool { !clicks.isEmpty }

    func captureCache(for clickID: UUID) -> ClickCaptureCache? { perClickCapture[clickID] }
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
