import Foundation
import os

// MARK: - Group-key Storage Port DTOs (Slice 4)

/// One member's group-key wrap, carried across the port as **opaque bytes** (PROTOCOL.md
/// §2 "GroupKeyWrap", §6.2). The `wrappedGroupKey` is the Click group key sealed under this
/// member's identity public key (`KeyWrap.wrap`), so only that member's Secure Enclave can
/// unwrap it. The port translates this to the RPC's base64 `MemberWrap` — the server stores
/// the bytes and routes them; it never holds a usable group key (§5.2).
struct GroupKeyMemberWrap: Equatable {
    let accountID: UUID
    let wrappedGroupKey: Data
}

/// One person's content key re-wrapped under a new group-key version (PROTOCOL.md §6.4 step
/// 3, §9.1 "the content-keys are re-wrapped under the new key"). Opaque bytes. Carried on
/// rotation so the roster survives the version bump without re-encrypting any embedding.
struct GroupRewrappedContentKey: Equatable {
    let personID: UUID
    let wrappedContentKey: Data
}

/// One element of an atomic `storeContentKeyWraps` call — a single content-key wrap, either the owner's
/// VAULT wrap (no version) or a Click GROUP wrap (under a named group-key version). Opaque bytes; the port
/// translates each to the RPC's `wraps[]` element (PROTOCOL.md §6.3; migration 0009). The whole array lands
/// in one transaction, which is what makes the all-Click content-key heal all-or-nothing (issue #496/#507).
enum ContentKeyWrapEntry: Equatable {
    /// The content key wrapped under the owner's vault key (owner-private access, no group-key version).
    case vault(wrappedContentKey: Data)
    /// The content key wrapped under a specific Click group-key version.
    case group(groupKeyVersionID: UUID, wrappedContentKey: Data)
}

/// One row of a member's group-key wraps for a Click (PROTOCOL.md §7.3 roster decrypt). A
/// member may hold several versions; `version` tells which roster wraps this key opens.
/// Opaque bytes — the Secure Enclave unwraps `wrappedGroupKey`.
struct GroupKeyWrapEntry: Equatable {
    let groupKeyVersionID: UUID
    let version: Int
    let wrappedGroupKey: Data
}

/// One active member's name re-sealed under a new group-key version on rotation (PROTOCOL.md
/// §9.6; migration 0031). Opaque bytes — the admin device decrypted the name under the OLD key
/// and re-sealed it under the NEW key; the server only stores the ciphertext.
struct MemberNameReSealEntry: Equatable {
    let accountID: UUID
    let nameCiphertext: Data
    let nameVersion: Int
}

/// The group-key-sealed PII carried over to the new version on rotation (PROTOCOL.md §9.6;
/// migration 0031): the Click name and each active member's name, all opaque bytes. Inviter
/// names are not carried — rotation revokes live invites instead.
struct GroupNameReSeals: Equatable {
    /// The Click name re-sealed under the new version, or `nil` to leave it unchanged.
    var clickNameCiphertext: Data?
    var members: [MemberNameReSealEntry]

    init(clickNameCiphertext: Data? = nil, members: [MemberNameReSealEntry] = []) {
        self.clickNameCiphertext = clickNameCiphertext
        self.members = members
    }
}

/// One row of `fetchRotationReSealInputs` (PROTOCOL.md §9.6; migration 0031) — the admin device's
/// pre-rotation read. One row per active member; `clickNameCiphertext` repeats the single
/// Click-name scalar. All opaque bytes; `nil` where the column is unset.
struct RotationReSealInputEntry: Equatable {
    let clickNameCiphertext: Data?
    let accountID: UUID
    /// The member's identity public key (the new-key wrap target), or `nil` if unpublished.
    let identityPublicKey: Data?
    let memberNameCiphertext: Data?
    let memberNameVersion: Int?
}

/// One row of a member's group-key VAULT wraps for a Click (migration 0054, ADR-0019 Option B).
/// The escrow counterpart of `GroupKeyWrapEntry`: the Click group key sealed under THIS account's
/// vault key (not its identity key), so it survives identity-key loss. Opaque bytes — the recovered
/// vault key unseals `wrappedGroupKey` on-device.
struct GroupKeyVaultWrapEntry: Equatable {
    let groupKeyVersionID: UUID
    let version: Int
    let wrappedGroupKey: Data
}

/// One row of a Click's roster ciphertext (PROTOCOL.md §7.3, §6.3). Per opted-in person and
/// template slot: the embedding ciphertext and the person's content key wrapped under the
/// Click group-key version named by `groupKeyVersionID`. All opaque bytes; the member
/// decrypts on-device with the group key of the matching version.
struct RosterCiphertextEntry: Equatable {
    let personID: UUID
    let templateIndex: Int
    let embeddingCiphertext: Data
    let modelVersion: String?
    let groupKeyVersionID: UUID
    let wrappedContentKey: Data
}

/// The Storage Port (data-model.md §2; PROTOCOL.md §5).
///
/// The protocol core depends only on this abstract interface. It "traffics *only* in
/// opaque ciphertext and identifiers. It never carries plaintext, and it never carries an
/// app-domain concept — it knows nothing of licences, premises, pricing, or roster
/// approval" (data-model §2). The concrete adapter (`ApiClientStoragePort`) implements it
/// by calling the family-6 RPCs — the only family the adapter calls.
///
/// Slice 3 defined the **owner / vault-key** operations. Slice 4 adds the **group-key**
/// operations — distribute / rotate / opt-in group wrap / member roster fetch — at the seams
/// the Slice-3 README named. All payloads stay opaque bytes + ids; no new cryptography and
/// no change to the owner path or the RPC layer.
protocol StoragePort {

    /// Store one owned (vault-side) template: the embedding ciphertext for the slot, plus
    /// the content key wrapped under the owner's vault key. Both are opaque bytes.
    ///
    /// Maps to `store_embedding` (the ciphertext) + `put_content_key_wraps` (one vault
    /// wrap). The server stores ciphertext and the wrap and can decrypt neither (§5.2).
    func storeOwnedTemplate(
        personID: UUID,
        templateIndex: Int,
        embeddingCiphertext: Data,
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws

    /// Store a whole person's template set (§4.3, §6.3): one embedding ciphertext per slot
    /// (`templateCiphertexts[i]` → slot `i`), plus the single content-key wrap that opens
    /// them all, wrapped under the owner's vault key. All opaque bytes.
    func storeOwnedTemplateSet(
        personID: UUID,
        templateCiphertexts: [Data],
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws

    /// Re-store a person's template ciphertexts WITHOUT touching any content-key wrap — the
    /// re-enrolment write (a look added / removed / re-captured after the first enrolment). The
    /// templates were re-sealed under the SAME content key (§6.3 "one embedding, many locks"),
    /// so the vault wrap and every Click group wrap already on the server keep opening them; only
    /// the embedding ciphertexts change. Maps to `store_embedding` per slot ONLY (no
    /// `put_content_key_wraps`). The caller clears the stale slots first via `reenroll_person`,
    /// so a now-shorter set leaves no orphaned higher-index rows behind. All opaque bytes.
    func restoreOwnedTemplateCiphertexts(
        personID: UUID,
        templateCiphertexts: [Data],
        modelVersion: String
    ) async throws

    /// Fetch an account's identity public key — the wrap target (public by construction,
    /// §5.1). Opaque bytes; `nil` if the account has not published a key yet.
    func fetchAccountPublicKey(accountID: UUID) async throws -> Data?

    // MARK: - Group-key operations (Slice 4)

    /// Add the `.group` content-key wrap of a person's content key, under a specific Click
    /// group-key version (PROTOCOL.md §6.3 / §4.1 step 7 "opted into a Click"). This is the
    /// guardian opt-in write: the embedding and content key are unchanged; only the outer
    /// group wrap is added, alongside the vault wrap already written. Maps to
    /// `put_content_key_wraps` with one `.group` wrap. Opaque bytes.
    func storeGroupContentKeyWrap(
        personID: UUID,
        groupKeyVersionID: UUID,
        wrappedContentKey: Data
    ) async throws

    /// Store a SET of a person's content-key wraps — the vault wrap AND/OR several Click group wraps — in
    /// ONE atomic `put_content_key_wraps` call (PROTOCOL.md §6.3; migration 0009 applies the whole `wraps[]`
    /// array in a single transaction). This is the all-or-nothing multi-wrap the content-key heal needs
    /// (issue #496/#507): a subset re-wrap IS the defect, so every wrap must land together or none. Opaque
    /// bytes; `storeGroupContentKeyWrap` above remains the single-wrap opt-in convenience.
    func storeContentKeyWraps(
        personID: UUID,
        wraps: [ContentKeyWrapEntry]
    ) async throws

    /// Distribute a Click group-key version on admit (PROTOCOL.md §6.2). The admin's device
    /// has wrapped the group key under each current member's identity public key; this hands
    /// the per-member wraps to the server to deliver. Maps to `distribute_group_key`
    /// (is_admin-gated). Idempotent on (version, account). Opaque bytes.
    @discardableResult
    func distributeGroupKey(
        clickID: UUID,
        version: Int,
        memberWraps: [GroupKeyMemberWrap]
    ) async throws -> UUID

    /// Rotate the Click group key on a membership change (PROTOCOL.md §6.4, §6.5, §9.1, §9.6).
    /// Mints `newVersion`, distributes the per-member wraps of the new key, re-wraps the roster
    /// content keys, re-seals the group-key-sealed PII (`nameReseals`: Click name + member names)
    /// under the new version, revokes live invites, and deletes `removedAccountID`'s old wraps
    /// (defence in depth). **Optimistic concurrency**: `expectedVersion` is the version the caller
    /// believes is current; the server rejects a stale rotation (errcode 40001) so two racing
    /// admins serialise — the second refetches and retries (§6.5). Maps to `rotate_group_key`
    /// (is_admin-gated, atomic). Opaque bytes.
    @discardableResult
    func rotateGroupKey(
        clickID: UUID,
        expectedVersion: Int,
        newVersion: Int,
        memberWraps: [GroupKeyMemberWrap],
        rewrappedContentKeys: [GroupRewrappedContentKey],
        nameReseals: GroupNameReSeals,
        removedAccountID: UUID?
    ) async throws -> UUID

    /// Fetch the admin device's pre-rotation re-seal inputs (PROTOCOL.md §9.6; migration 0031):
    /// the Click name ciphertext + each active member's account_id, identity public key, and
    /// member-name ciphertext/version, all opaque bytes. Maps to `fetch_rotation_reseal_inputs`
    /// (is_admin-gated). The admin re-seals every group-key-sealed name under the new version
    /// before calling `rotateGroupKey`.
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputEntry]

    /// Fetch the calling member's group-key wraps for a Click (PROTOCOL.md §7.3). One row
    /// per version wrapped for this member; the Secure Enclave unwraps each. Maps to
    /// `fetch_my_group_key_wraps` (is_member-gated). Opaque bytes.
    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapEntry]

    /// Fetch a Click's roster ciphertext for on-device recognition (PROTOCOL.md §7.3, §6.3).
    /// Per approved-opt-in person and template slot: the embedding ciphertext and the
    /// content-key group wrap(s) for this Click's versions. Maps to `fetch_roster_ciphertext`
    /// (is_member-gated; secrecy beyond membership is crypto-gated, not access-gated). Opaque
    /// bytes — the member decrypts on-device with the held group key of the matching version.
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextEntry]

    // MARK: - Group-key vault escrow (ADR-0019 Option B)

    /// Escrow the calling account's group key for one version UNDER ITS VAULT KEY (migration 0054,
    /// ADR-0019 Option B). The durability write: the group key sealed under the iCloud-escrowed vault
    /// key survives identity-key loss, so a peer Click the account administers keeps recognising after
    /// a reinstall / sign-out mints a fresh identity key. Maps to `put_group_key_vault_wrap`
    /// (is_admin-gated on the resolved Click, idempotent on (account, version)). Opaque bytes.
    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: Data) async throws

    /// Fetch the calling account's group-key vault wraps for a Click, all versions (migration 0054,
    /// ADR-0019 Option B recovery). One row per escrowed version; the recovered vault key unseals each.
    /// Maps to `fetch_my_group_key_vault_wraps` (is_member-gated). Opaque bytes.
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapEntry]

    /// Fetch an OWNED person's `vault_key` content-key wrap — the HOME-CLICK-INDEPENDENT recovery
    /// seam (migration 0029, PROTOCOL.md §4.2 / §6.3). The owner always holds this wrap (written at
    /// enrolment) and the account's vault key always opens it, so the content key can be recovered
    /// WITHOUT a Click's group key — which is what lets a name/age-band re-seal succeed even when the
    /// account's home (family) Click is stale/duplicate/empty (issue #337). Maps to
    /// `fetch_my_person_vault_wrap` (is_guardian-gated). Opaque bytes; `nil` when the person has no
    /// vault wrap (an unconverted/foreign row) → the caller falls back to the group-key path.
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> Data?

    /// The opaque Click IDs an OWNED person is opted into, EXCLUDING the home (family) Click — the
    /// server-sourced enumeration the all-Click content-key re-wrap uses (issue #496/#507). Maps to
    /// `list_my_people_click_exposure` (migration 0019, is_guardian-gated), filtered to `personID`. Only
    /// opaque ids cross the port — no names, no plaintext — so this stays within the port's "ciphertext +
    /// ids only" contract. The home Click is excluded server-side; the re-wrap caller adds it explicitly.
    func listMyPeopleClickExposure(personID: UUID) async throws -> [PersonClickExposureID]
}

/// One opaque (person, Click) exposure id pair — the only fields the content-key re-wrap needs from
/// `list_my_people_click_exposure` (everything else the RPC returns is app-domain PII the Storage Port
/// must not traffic in). `clickID` is the Click the person is opted into; the re-wrap recovers each
/// Click's CURRENT held group-key version itself (the exposure read carries no key material).
struct PersonClickExposureID: Equatable {
    let personID: UUID
    let clickID: UUID
}

/// The concrete Storage Port: implements the abstract port by calling the family-6 RPCs
/// through the typed `KeyDistributionApi` (which `ApiClient` conforms to).
///
/// It is a pure translation layer: opaque `Data` ⇄ base64 string ⇄ RPC. It performs no
/// cryptography and holds no key — all sealing happens in `VaultCryptoService` before the
/// bytes reach the port, which is exactly why the port can be "opaque ciphertext only".
struct ApiClientStoragePort: StoragePort {
    private let api: KeyDistributionApi

    init(api: KeyDistributionApi) { self.api = api }

    /// Always-on logger for malformed server ciphertext (issue #446). A wrap/ciphertext that fails to
    /// decode is a server-side corruption signal that must never be invisible — it carries no plaintext,
    /// no key material, only the field name and opaque id, so it is safe to log at `.public`.
    private static let log = Logger(subsystem: "camera.myclick", category: "storage-port")

    /// Decode a server base64 field that MUST be present, logging loudly (issue #446) when it fails to
    /// decode so a malformed-ciphertext corruption is never silent. Falls back to `Data()` — the empty
    /// wrap/ciphertext then fails AES-GCM open downstream, so the affected roster row is skipped and its
    /// face stays obscured (fail-closed, the correct privacy outcome); the log is what makes the root
    /// cause (server data corruption) VISIBLE rather than a silently-shrinking roster. An empty input
    /// string legitimately decodes to empty `Data` and is NOT flagged — only a non-empty string that the
    /// decoder rejected is a corruption signal.
    private static func requireServerBase64(_ base64: String, field: String, id: UUID) -> Data {
        if let data = decodeServerBase64(base64) { return data }
        log.error("malformed server base64 in \(field, privacy: .public) for id \(id, privacy: .public); returning empty — row will be skipped downstream")
        return Data()
    }

    /// Decode opaque bytes the server returned as base64.
    ///
    /// **Why `.ignoreUnknownCharacters` is load-bearing.** Every base64 the RPCs return is
    /// produced by PostgreSQL `encode(bytea, 'base64')`, which follows the MIME/PEM convention
    /// of inserting a `\n` every 64 output characters (RFC 2045). Any blob whose base64 is
    /// longer than 64 chars — which is *every* wrap and ciphertext here (a 126-byte group-key
    /// wrap → 170 chars / 2 newlines; a 65-byte identity pubkey → 89 chars / 1 newline) — comes
    /// back with embedded newlines. `Data(base64Encoded:)` with the DEFAULT options rejects any
    /// whitespace and returns `nil`, so without this flag every multi-line wrap silently decoded
    /// to nothing — the held-group-key fetch came back empty on a real backend and enrolment
    /// failed at opt-in. The Swift-side encoder (`base64EncodedString()`) emits no newlines, so
    /// the mock-backed unit tests round-tripped fine and never caught it; only a live Postgres
    /// reproduces the newlines. `.ignoreUnknownCharacters` skips the newlines and decodes the
    /// payload; it does not weaken validation of the actual base64 alphabet.
    private static func decodeServerBase64(_ base64: String) -> Data? {
        Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
    }

    func storeOwnedTemplate(
        personID: UUID,
        templateIndex: Int,
        embeddingCiphertext: Data,
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws {
        // 1. The embedding ciphertext for this slot (opaque base64).
        try await api.storeEmbedding(
            personID: personID,
            templateIndex: templateIndex,
            ciphertextBase64: embeddingCiphertext.base64EncodedString(),
            modelVersion: modelVersion)

        // 2. The content key wrapped under the owner's vault key (owner-private access).
        //    Exactly one vault wrap; the group wraps are Slice 4.
        try await api.putContentKeyWraps(
            personID: personID,
            wraps: [.vault(wrappedContentKeyBase64: wrappedContentKey.base64EncodedString())])
    }

    /// Store a person's template slots — one `store_embedding` per slot, in slot order (§6.3, §7.3).
    /// The single-writer for the per-slot embedding upsert loop shared by `storeOwnedTemplateSet`
    /// (enrolment) and `restoreOwnedTemplateCiphertexts` (re-seal restore): `templateIndex` is the
    /// enumeration offset (0-based slot index), the ciphertext is passed as opaque base64, unchanged.
    /// Pure translation — no cryptography, no key material — like the rest of the port.
    private func storeEmbeddingSlots(
        _ ciphertexts: [Data],
        forPerson personID: UUID,
        modelVersion: String
    ) async throws {
        for (index, ciphertext) in ciphertexts.enumerated() {
            try await api.storeEmbedding(
                personID: personID,
                templateIndex: index,
                ciphertextBase64: ciphertext.base64EncodedString(),
                modelVersion: modelVersion)
        }
    }

    func storeOwnedTemplateSet(
        personID: UUID,
        templateCiphertexts: [Data],
        wrappedContentKey: Data,
        modelVersion: String
    ) async throws {
        // One store_embedding per slot (opaque base64).
        try await storeEmbeddingSlots(templateCiphertexts, forPerson: personID, modelVersion: modelVersion)
        // A single vault wrap of the person's one content key (§6.3).
        try await api.putContentKeyWraps(
            personID: personID,
            wraps: [.vault(wrappedContentKeyBase64: wrappedContentKey.base64EncodedString())])
    }

    func restoreOwnedTemplateCiphertexts(
        personID: UUID,
        templateCiphertexts: [Data],
        modelVersion: String
    ) async throws {
        // One store_embedding per slot — and NOTHING else. The content key is unchanged
        // (re-sealed under the same key), so the existing vault + group wraps still open these
        // ciphertexts; re-putting them would be a wasteful no-op write. The caller has already
        // cleared the stale slots via reenroll_person, so the upsert lands in clean slots.
        try await storeEmbeddingSlots(templateCiphertexts, forPerson: personID, modelVersion: modelVersion)
    }

    func fetchAccountPublicKey(accountID: UUID) async throws -> Data? {
        guard let base64 = try await api.fetchAccountPubkey(accountID: accountID) else { return nil }
        return Self.decodeServerBase64(base64)
    }

    // MARK: - Group-key operations (Slice 4)
    //
    // Pure translation, exactly like the owner path above: opaque `Data` ⇄ base64 ⇄ RPC.
    // The adapter performs no cryptography and holds no key — all sealing (the group key
    // under member pubkeys; content keys under the group key) happens in `GroupKeyService`
    // before the bytes reach the port. That is what keeps the port "opaque ciphertext only".

    func storeGroupContentKeyWrap(
        personID: UUID,
        groupKeyVersionID: UUID,
        wrappedContentKey: Data
    ) async throws {
        // One `.group` content-key wrap (§6.3). The RPC upserts the (person, version) wrap,
        // leaving the person's vault wrap and embedding ciphertext untouched.
        try await api.putContentKeyWraps(
            personID: personID,
            wraps: [.group(
                versionID: groupKeyVersionID,
                wrappedContentKeyBase64: wrappedContentKey.base64EncodedString())])
    }

    func storeContentKeyWraps(
        personID: UUID,
        wraps: [ContentKeyWrapEntry]
    ) async throws {
        // Pure translation: each port-level entry → the RPC's `ContentKeyWrap` element. The whole array
        // is applied in ONE transaction server-side (migration 0009), so the multi-wrap heal is atomic.
        let rpcWraps: [ContentKeyWrap] = wraps.map { entry in
            switch entry {
            case .vault(let wrappedContentKey):
                return .vault(wrappedContentKeyBase64: wrappedContentKey.base64EncodedString())
            case .group(let groupKeyVersionID, let wrappedContentKey):
                return .group(versionID: groupKeyVersionID,
                              wrappedContentKeyBase64: wrappedContentKey.base64EncodedString())
            }
        }
        try await api.putContentKeyWraps(personID: personID, wraps: rpcWraps)
    }

    @discardableResult
    func distributeGroupKey(
        clickID: UUID,
        version: Int,
        memberWraps: [GroupKeyMemberWrap]
    ) async throws -> UUID {
        try await api.distributeGroupKey(
            clickID: clickID,
            version: version,
            memberWraps: memberWraps.map {
                MemberWrap(accountID: $0.accountID,
                           wrappedGroupKeyBase64: $0.wrappedGroupKey.base64EncodedString())
            })
    }

    @discardableResult
    func rotateGroupKey(
        clickID: UUID,
        expectedVersion: Int,
        newVersion: Int,
        memberWraps: [GroupKeyMemberWrap],
        rewrappedContentKeys: [GroupRewrappedContentKey],
        nameReseals: GroupNameReSeals,
        removedAccountID: UUID?
    ) async throws -> UUID {
        // The server enforces the optimistic-concurrency guard on expectedVersion (§6.5);
        // a stale rotation throws (errcode 40001) and the caller refetches and retries.
        try await api.rotateGroupKey(
            clickID: clickID,
            expectedVersion: expectedVersion,
            newVersion: newVersion,
            memberWraps: memberWraps.map {
                MemberWrap(accountID: $0.accountID,
                           wrappedGroupKeyBase64: $0.wrappedGroupKey.base64EncodedString())
            },
            rewrappedContentKeys: rewrappedContentKeys.map {
                RewrappedContentKey(personID: $0.personID,
                                    wrappedContentKeyBase64: $0.wrappedContentKey.base64EncodedString())
            },
            nameReseals: GroupNameReseals(
                clickNameCiphertextBase64: nameReseals.clickNameCiphertext?.base64EncodedString(),
                members: nameReseals.members.map {
                    MemberNameReseal(accountID: $0.accountID,
                                     nameCiphertextBase64: $0.nameCiphertext.base64EncodedString(),
                                     nameVersion: $0.nameVersion)
                }),
            removedAccountID: removedAccountID)
    }

    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputEntry] {
        try await api.fetchRotationReSealInputs(clickID: clickID).map { row in
            RotationReSealInputEntry(
                clickNameCiphertext: row.clickNameCiphertextBase64.flatMap(Self.decodeServerBase64),
                accountID: row.accountID,
                identityPublicKey: row.identityPublicKeyBase64.flatMap(Self.decodeServerBase64),
                memberNameCiphertext: row.memberNameCiphertextBase64.flatMap(Self.decodeServerBase64),
                memberNameVersion: row.memberNameVersion)
        }
    }

    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapEntry] {
        try await api.fetchMyGroupKeyWraps(clickID: clickID).map { row in
            GroupKeyWrapEntry(
                groupKeyVersionID: row.groupKeyVersionID,
                version: row.version,
                // Loud on malformed server base64 (issue #446) — a bad wrap fails to unwrap downstream, so
                // the row is skipped and the face stays obscured; the log makes the corruption visible.
                wrappedGroupKey: Self.requireServerBase64(row.wrappedGroupKeyBase64,
                                                          field: "wrappedGroupKey",
                                                          id: row.groupKeyVersionID))
        }
    }

    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextEntry] {
        try await api.fetchRosterCiphertext(clickID: clickID).map { row in
            RosterCiphertextEntry(
                personID: row.personID,
                templateIndex: row.templateIndex,
                // Loud on malformed server base64 (issue #446): a bad embedding/content-key ciphertext
                // fails downstream and the person's row drops (fail-closed) — but the log surfaces the
                // server-data corruption instead of a silently-shrinking roster.
                embeddingCiphertext: Self.requireServerBase64(row.embeddingCiphertextBase64,
                                                              field: "embeddingCiphertext",
                                                              id: row.personID),
                modelVersion: row.modelVersion,
                groupKeyVersionID: row.groupKeyVersionID,
                wrappedContentKey: Self.requireServerBase64(row.wrappedContentKeyBase64,
                                                            field: "wrappedContentKey",
                                                            id: row.personID))
        }
    }

    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: Data) async throws {
        // Pure translation: opaque Data → base64 → RPC. The sealing (the group key under the vault key)
        // happens in `GroupKeyDurabilityService` before the bytes reach the port (ADR-0019 Option B).
        try await api.putGroupKeyVaultWrap(
            groupKeyVersionID: groupKeyVersionID,
            wrappedGroupKey: wrappedGroupKey.base64EncodedString())
    }

    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapEntry] {
        try await api.fetchMyGroupKeyVaultWraps(clickID: clickID).map { row in
            GroupKeyVaultWrapEntry(
                groupKeyVersionID: row.groupKeyVersionID,
                version: row.version,
                // Same `.ignoreUnknownCharacters` discipline as every server-base64 read (Postgres
                // `encode(bytea,'base64')` inserts newlines every 64 chars); loud on a malformed decode
                // (issue #446) so server corruption is visible rather than a silent empty wrap.
                wrappedGroupKey: Self.requireServerBase64(row.wrappedGroupKeyBase64,
                                                          field: "wrappedGroupKey(vault)",
                                                          id: row.groupKeyVersionID))
        }
    }

    func fetchMyPersonVaultWrap(personID: UUID) async throws -> Data? {
        // `nil` (no vault wrap → caller falls back to the group-key path) is distinct from an empty
        // Data; decode only a present base64 string. The same `.ignoreUnknownCharacters` discipline
        // as every other server-base64 read (Postgres `encode(bytea,'base64')` inserts newlines).
        guard let base64 = try await api.fetchMyPersonVaultWrap(personID: personID) else { return nil }
        return Self.decodeServerBase64(base64)
    }

    func listMyPeopleClickExposure(personID: UUID) async throws -> [PersonClickExposureID] {
        // The RPC returns ALL the caller's people's exposures; filter to this person and keep ONLY the
        // opaque ids — the port never carries the names / categories / opt-in state the row also holds.
        try await api.listMyPeopleClickExposure()
            .filter { $0.personID == personID }
            .map { PersonClickExposureID(personID: $0.personID, clickID: $0.clickID) }
    }
}
