import Foundation
import CryptoKit
import os

/// A held group-key version: the server-assigned version row id paired with the symmetric
/// key the holder recovered for it (PROTOCOL.md §2, §6). Used wherever a caller needs to
/// name *which* version a key belongs to — opting a person in (§6.3) and matching roster
/// rows to the right key on decrypt (§7.3).
struct GroupKeyVersionRef: Equatable {
    /// The server's `group_key_version` row id (migration 0009).
    let versionID: UUID
    /// The recovered group key for that version.
    let key: GroupKey
    /// The integer generation stamp (§2). Lets the member prefer the newest version it holds
    /// when the same person is wrapped under several versions after a rotation (§7.3).
    /// Defaults to `0` when unknown (e.g. an opt-in ref the caller builds by hand).
    var version: Int = 0
}

/// The result of distributing or rotating: the new version row's id and its integer stamp.
///
/// `newGroupKey` carries the GroupKey material the operation established (create) or freshly minted
/// (rotate), so a caller can escrow it under the account's vault key (ADR-0019 Option B) without the
/// service having to load it again. It is OPTIONAL and defaults to `nil` purely for source
/// compatibility — every existing caller that only reads `versionID`/`version` is unaffected, and a
/// test double that fabricates a result need not supply a key. The two real producers
/// (`createAndDistribute`, `rotate`) DO populate it.
struct DistributedGroupKey: Equatable {
    let versionID: UUID
    let version: Int
    /// The group-key material this operation established/minted, for vault escrow (ADR-0019 Option B).
    var newGroupKey: GroupKey? = nil
}

/// The per-Click group-key ratchet — the composition root for the three roles (PROTOCOL.md
/// §6, §9). It is the Slice-4 counterpart of `CryptoCore`'s owner path: it wires
/// `KeyWrap` (the group key under each member's identity pubkey, §6.2), `VaultCryptoService`
/// (a content key under the group key, §6.3), and the `StoragePort` group operations, and
/// holds no key of its own.
///
/// **No new cryptography.** Every wrap/unwrap reuses a Slice-3 primitive:
///   * the group key is sealed under a member's identity public key with `KeyWrap.wrap`
///     (ECIES over P-256) and recovered with `KeyWrap.unwrap` (§6.2);
///   * a person's content key is sealed under the group key with
///     `VaultCryptoService.wrapContentKey(_:under:)` (AES-256-GCM symmetric wrap) and
///     recovered with `BlobCrypto.unwrap` (§6.3);
///   * the embedding ciphertext is never re-encrypted — only the small content-key wrap is
///     multiplied per audience (§6.3 "one embedding, many locks").
///
/// The three roles:
///   * **admin** — `createAndDistribute` (first admit, §6.2) and `rotate` (membership
///     change / revocation, §6.4/§6.5/§9);
///   * **guardian** — `optInPerson` (add the `.group` content-key wrap, §6.3);
///   * **member** — `fetchHeldGroupKeys` + `decryptRoster` (recover the held group keys and
///     decrypt the opted-in roster for matching, §7.3).
struct GroupKeyService {
    private let storagePort: StoragePort

    /// Dedicated, privacy-safe logger for the group-key recovery path. It records *that* an
    /// unwrap failed and *why* (the error case + the wrap's byte length) — never any key
    /// material, plaintext, or wrap bytes. A held-group-key fetch that silently returns empty
    /// is the failure that stalls enrolment at opt-in (the writer then fails loud with
    /// `NoHeldGroupKeyError`); this logger turns a previously invisible skip into a line a
    /// future on-device run can be read back from the device log to pinpoint the cause.
    private static let log = Logger(subsystem: "camera.myclick", category: "GroupKeyService")

    init(storagePort: StoragePort) {
        self.storagePort = storagePort
    }

    // MARK: - Admin: create & distribute (§6.2)

    /// Distribute a Click's first group key (version 1) to its initial members. The admin's
    /// device wraps the group key under each member's identity public key (`KeyWrap.wrap`),
    /// so only that member's Secure Enclave can unwrap it; the server stores and routes the
    /// wraps but never holds a usable group key (§5.2, §6.2). "Distribution rides on admin
    /// approval" — the caller invokes this from the admit action (§6.2).
    @discardableResult
    func createAndDistribute(
        clickID: UUID,
        groupKey: GroupKey,
        members: [(accountID: UUID, identityPublicKey: P256.KeyAgreement.PublicKey)]
    ) async throws -> DistributedGroupKey {
        let version = GroupKeyVersion.initialVersion
        let wraps = try members.map { member in
            GroupKeyMemberWrap(
                accountID: member.accountID,
                wrappedGroupKey: try KeyWrap.wrap(groupKey.symmetricKey, under: member.identityPublicKey))
        }
        let versionID = try await storagePort.distributeGroupKey(
            clickID: clickID, version: version, memberWraps: wraps)
        return DistributedGroupKey(versionID: versionID, version: version, newGroupKey: groupKey)
    }

    // MARK: - Admin: admit a new member → distribute the CURRENT key (§6.2)

    /// Hand the Click's **current** group key to a freshly-admitted member (PROTOCOL.md §6.2).
    /// "When a new member is admitted, the admin's device wraps the **current** group key under
    /// the new member's identity public key and hands the wrapped key to the server to deliver."
    ///
    /// This is an ADD, not a rotation: it stores ONE extra `GroupKeyWrap` for the new member at
    /// the version the Click is already on — no new version is minted, and no content key is
    /// re-wrapped. Adding a member needs no forward secrecy (the new member is *gaining* access,
    /// not being cut off), so the cheap distribute-current path is both sufficient and correct;
    /// rotation (`rotate`) is reserved for leave/remove, where forward-only revocation is the
    /// point (§6.4 / §9). One identity wrap, nothing else touched.
    ///
    /// > **A §6.4 wording nuance, deliberately resolved to §6.2.** §6.4 lists "someone joins"
    /// > among the rotation triggers, while §6.2 says admission wraps the *current* key. We build
    /// > to §6.2 — distributing the current version on an admit is cheaper (one wrap vs. a whole
    /// > re-key + roster re-wrap) and gives the same end state for an ADD, since a join grants
    /// > access rather than revoking it. (Flagged for a possible §6.4 clarification; the protocol
    /// > is unchanged here.)
    ///
    /// The caller (`CryptoCore`) supplies the held current version it recovered as a member — the
    /// service never loads a key itself. The new member's identity public key is fetched across
    /// the port (`fetchAccountPublicKey`); a member with no published key fails loud
    /// (`NoPublishedKeyError`) rather than silently admitting a keyless member.
    func distributeCurrentKey(
        toNewMember newMemberID: UUID,
        currentVersion: GroupKeyVersionRef,
        inClick clickID: UUID
    ) async throws {
        // 1. Fetch the new member's identity public key — the wrap target (§5.1). Fail loud if
        //    the account never published one: we must never distribute to a key we can't name.
        guard let pubkeyData = try await storagePort.fetchAccountPublicKey(accountID: newMemberID) else {
            throw DistributeError.noPublishedKey(accountID: newMemberID)
        }
        let recipient: P256.KeyAgreement.PublicKey
        do {
            recipient = try P256.KeyAgreement.PublicKey(x963Representation: pubkeyData)
        } catch {
            throw DistributeError.malformedPublicKey(accountID: newMemberID)
        }

        // 2. Wrap the CURRENT group key under the new member's identity public key (ECIES over
        //    P-256; only their Secure Enclave can unwrap it).
        let wrapped = try KeyWrap.wrap(currentVersion.key.symmetricKey, under: recipient)

        // 3. Add exactly ONE wrap for the new member at the CURRENT version — no rotation, no
        //    content-key re-wrap. `distribute_group_key` upserts per (version, account), so this
        //    leaves every existing member's wrap and the whole roster untouched (§6.2).
        try await storagePort.distributeGroupKey(
            clickID: clickID,
            version: currentVersion.version,
            memberWraps: [GroupKeyMemberWrap(accountID: newMemberID, wrappedGroupKey: wrapped)])
    }

    /// Why a `distributeCurrentKey` can refuse to proceed (§6.2). Both are fail-loud: the admit
    /// orchestration must NOT flip the membership to active if distribution can't complete, or it
    /// would activate a member who holds no group key and could decrypt nothing (a keyless member).
    enum DistributeError: Error, Equatable {
        /// The new member has never published an identity key, so there is no wrap target.
        case noPublishedKey(accountID: UUID)
        /// The published key bytes are not a valid P-256 public key.
        case malformedPublicKey(accountID: UUID)
    }

    // MARK: - Guardian: opt-in → `.group` content-key wrap (§6.3)

    /// Opt a person into a Click: add the `.group` wrap of that person's existing content
    /// key, under the Click's group key (§6.3). The embedding ciphertext and the content key
    /// are **unchanged** — only the outer wrap is added, alongside the owner's vault wrap.
    /// This is the cryptographic shadow of "opt-in" (canonical model §2): a person's content
    /// key is now also openable by every current member of the Click.
    func optInPerson(
        personID: UUID,
        contentKey: SymmetricKey,
        groupKeyVersion: GroupKeyVersionRef
    ) async throws {
        let wrapped = try BlobCrypto.wrap(contentKey, under: groupKeyVersion.key.symmetricKey)
        try await storagePort.storeGroupContentKeyWrap(
            personID: personID,
            groupKeyVersionID: groupKeyVersion.versionID,
            wrappedContentKey: wrapped)
    }

    // MARK: - App-domain PII fields under the GROUP key (E2EE at rest — Click name)

    /// Seal one app-domain PII field (a Click's name) under a Click GROUP KEY (AES-256-GCM). This is
    /// the SAME AEAD the content-key field seals use (`VaultCryptoService.sealField`), only the outer
    /// key is the group key instead of a content key — the name "is just one more thing the group key
    /// locks" (spec §3): exactly the audience that already holds the group key (every Click member)
    /// can read the name, and the server, holding only ciphertext, reads neither the roster nor the
    /// name. No new key material is introduced; this is literally `BlobCrypto.seal` under the group key.
    func sealField(_ plaintext: Data, underGroupKey groupKey: GroupKey) throws -> Data {
        try BlobCrypto.seal(plaintext, with: groupKey.symmetricKey)
    }

    /// Open one app-domain PII field sealed under a Click group key (the mirror of `sealField`).
    /// AES-GCM is authenticated, so a wrong group key or a tampered/truncated ciphertext THROWS
    /// rather than yielding attacker-chosen text — which the decrypt-on-read path turns into
    /// fail-closed (the Click shows no name), never a plaintext fallback.
    func openField(_ ciphertext: Data, underGroupKey groupKey: GroupKey) throws -> Data {
        try BlobCrypto.open(ciphertext, with: groupKey.symmetricKey)
    }

    // MARK: - Member: recover held group keys (§7.3)

    /// Recover every group-key version this member currently holds for a Click. Each wrap is
    /// unwrapped with the member's identity key (its private half performs the ECDH; on a
    /// Secure Enclave device the scalar never leaves the chip). Returns a versionID → held
    /// key map — a removed member's fetch returns nothing for a version it was not wrapped
    /// for, which is exactly how revocation locks them out (§9.1).
    func fetchHeldGroupKeys(clickID: UUID, identity: IdentityKey) async throws -> [UUID: GroupKeyVersionRef] {
        let rows = try await storagePort.fetchMyGroupKeyWraps(clickID: clickID)
        var held: [UUID: GroupKeyVersionRef] = [:]
        for row in rows {
            // A wrap that fails to open is skipped, not fatal — a member may legitimately
            // hold a subset; fail-closed means an un-openable version simply yields no key.
            // But log WHY before skipping: an empty `held` map (every wrap failing) is what
            // stalls enrolment at opt-in, and a silent `try?` left no trace on-device. The log
            // is privacy-safe — error case + wrap length only, never key/wrap bytes.
            let key: SymmetricKey
            do {
                key = try KeyWrap.unwrap(row.wrappedGroupKey, with: identity)
            } catch {
                Self.log.error(
                    "Group-key unwrap failed for version \(row.version, privacy: .public); skipping (fail-closed). wrapBytes=\(row.wrappedGroupKey.count, privacy: .public) error=\(String(describing: error), privacy: .public)")
                #if DEBUG || MYCLICK_DEVELOPER
                // Share-diag (#503): the identity unwrap of a group-key wrap failed — the device cannot
                // recover this version at all (no held key to fingerprint, no witness here). Records the
                // bare signature so a device read sees WHICH version the device could not unwrap.
                ShareDiagnostic.record(
                    clickID: clickID, reason: "fetchHeldGroupKeys.unwrapFailed",
                    heldKey: nil, heldVersion: row.version, witnessContentWrap: nil)
                #endif
                continue
            }
            held[row.groupKeyVersionID] = GroupKeyVersionRef(
                versionID: row.groupKeyVersionID, key: GroupKey(key), version: row.version)
        }
        return held
    }

    // MARK: - Member: decrypt the opted-in roster for matching (§7.3)

    /// Decrypt a Click's roster into the plaintext templates a member matches against
    /// (§7.3). For each roster row, the held group key of the row's version unwraps the
    /// person's content key, which decrypts the embedding. Rows whose version this member
    /// does not hold are skipped — a removed member, holding only a dead version, decrypts
    /// nothing (§9.1). Returns `personID → its plaintext templates` (in slot order), plus the
    /// fail-loud `undecryptablePersonIDs` set (#457).
    ///
    /// ## Fail-loud on a silently-undecryptable enrolment (#457)
    ///
    /// The recognition behaviour is UNCHANGED — good faces still decrypt, and a person whose
    /// version this member does not hold still decrypts to nothing (the legitimate fail-closed
    /// "not distributed to me"). What is ADDED is detection of the dangerous middle case: a person
    /// for whom this device HELD the group-key version (so it SHOULD have been able to decrypt) yet
    /// EVERY one of their slots failed the content-key unwrap or the embedding open — an orphaned or
    /// corrupt enrolment. That person used to just vanish from the roster (a `try?` + `continue` per
    /// row) and be treated as a stranger in the photographer's own photos, with no signal anywhere;
    /// a real 2026-06-25 incident took a custom diagnostic to find. We now collect those person ids
    /// and log loudly. The CRITICAL line is `attempted` vs the missing-version case: a row whose
    /// version is NOT held is the legitimate case and never enters `attempted`, so it can never be
    /// flagged. A person with SOME slots decrypted is a partial success — present in `roster`, never
    /// undecryptable.
    ///
    /// > The caller owns the §7.3 zeroing of the returned plaintext at session end — this
    /// > service hands back the decrypted roster; it does not retain it.
    func decryptRoster(clickID: UUID, identity: IdentityKey) async throws -> DecryptedRoster {
        let held = try await fetchHeldGroupKeys(clickID: clickID, identity: identity)
        let rows = try await storagePort.fetchRosterCiphertext(clickID: clickID)

        // After a rotation, the SAME person's content key is wrapped under several versions
        // (the opt-in version plus each carry-over version), and a member may hold more than
        // one. The roster must be ONE template set per person, not a copy per version. So for
        // each (person, templateIndex) slot we keep the decryption under the **newest version
        // the member holds** and ignore the older duplicates — the newest version is the live
        // one a removed member cannot have, so preferring it is also the strictest reading of
        // "the roster is sealed under the latest version" (§7.3 / §9.1).
        var contentKeyCache: [ContentKeyCacheKey: SymmetricKey] = [:]
        // (person, templateIndex) -> (versionUsed, plaintext) — keep the highest version seen.
        var bestSlot: [SlotKey: (version: Int, plaintext: Data)] = [:]
        // FAIL-LOUD detection (#457): the persons for whom we held at least one row's version — so we
        // SHOULD be able to decrypt them. The "not distributed to me" (version not held) case is
        // deliberately NOT recorded here, so it can never be mistaken for an undecryptable enrolment.
        var attempted: Set<UUID> = []

        for row in rows {
            guard let versionRef = held[row.groupKeyVersionID] else {
                continue   // this member does not hold the row's version → cannot decrypt it (legit)
            }
            // We hold this row's version, so this person is one we SHOULD be able to decrypt. Record
            // the attempt BEFORE the unwrap/open: a person who ends up with no decrypted slot despite
            // being attempted is the undecryptable (orphaned/corrupt) case (#457).
            attempted.insert(row.personID)
            let slotKey = SlotKey(personID: row.personID, templateIndex: row.templateIndex)
            // Skip a row we already covered with a newer (or equal) version.
            if let existing = bestSlot[slotKey], existing.version >= versionRef.version { continue }

            let cacheKey = ContentKeyCacheKey(personID: row.personID, versionID: row.groupKeyVersionID)
            let contentKey: SymmetricKey
            if let cached = contentKeyCache[cacheKey] {
                contentKey = cached
            } else {
                // Skip a wrap we hold the version for but cannot open (fail-closed), but log WHY
                // first (#613): a bare `try?` collapsed a transient runtime error (memory pressure,
                // I/O) into the same silent skip as a genuine AES-GCM auth failure, so a person
                // dropped from the roster by a transient error looked identical to one legitimately
                // not opted in to us. Privacy-safe: person id + error case only, never key/wrap bytes.
                let ck: SymmetricKey
                do {
                    ck = try BlobCrypto.unwrap(row.wrappedContentKey, under: versionRef.key.symmetricKey)
                } catch {
                    Self.log.error(
                        "decryptRoster: content-key unwrap failed for person \(row.personID.uuidString, privacy: .public); skipping slot (fail-closed). wrapBytes=\(row.wrappedContentKey.count, privacy: .public) error=\(String(describing: error), privacy: .public)")
                    continue
                }
                contentKeyCache[cacheKey] = ck
                contentKey = ck
            }
            let plaintext: Data
            do {
                plaintext = try BlobCrypto.open(row.embeddingCiphertext, with: contentKey)
            } catch {
                Self.log.error(
                    "decryptRoster: embedding open failed for person \(row.personID.uuidString, privacy: .public); skipping slot (fail-closed). ctBytes=\(row.embeddingCiphertext.count, privacy: .public) error=\(String(describing: error), privacy: .public)")
                continue
            }
            bestSlot[slotKey] = (versionRef.version, plaintext)
        }

        // Regroup the winning slots per person, in slot order.
        var rosterSlots: [UUID: [(index: Int, plaintext: Data)]] = [:]
        for (slot, value) in bestSlot {
            rosterSlots[slot.personID, default: []].append((slot.templateIndex, value.plaintext))
        }
        var roster: [UUID: [Data]] = [:]
        for (personID, slots) in rosterSlots {
            roster[personID] = slots.sorted { $0.index < $1.index }.map(\.plaintext)
        }

        // FAIL-LOUD (#457): a person we ATTEMPTED (held the version for) but who ended with NO
        // decrypted slot = held the group key yet the content-key/embedding would not open. Partial
        // success (≥1 slot in `roster`) is NOT flagged. A version not held was never attempted.
        let succeeded = Set(roster.keys)   // a key exists here only with ≥1 non-empty decrypted slot
        let undecryptable = attempted.subtracting(succeeded)
        if !undecryptable.isEmpty {
            // Privacy: UUIDs + count only — never key, wrap, or template bytes. The ids let an
            // on-device read pinpoint WHICH enrolments to re-enrol; the count drives the banner.
            Self.log.error(
                "Undecryptable enrolment(s) in Click \(clickID, privacy: .public): \(undecryptable.count, privacy: .public) person(s) \(undecryptable.map(\.uuidString).sorted().joined(separator: ","), privacy: .public) — held the group key but content-key/embedding would not open — orphaned/corrupt enrolment, fail-loud (#457)")
            #if DEBUG || MYCLICK_DEVELOPER
            // Share-diag (#503): we DO hold a version for these persons yet their content won't open.
            // Record the held key for one affected person's version + that person's content wrap as the
            // witness, so the device read shows whether the held-key fingerprint actually opens the content.
            if let person = undecryptable.first,
               let row = rows.first(where: { $0.personID == person && held[$0.groupKeyVersionID] != nil }),
               let versionRef = held[row.groupKeyVersionID] {
                ShareDiagnostic.record(
                    clickID: clickID, reason: "decryptRoster.undecryptablePerson",
                    heldKey: versionRef.key.symmetricKey, heldVersion: versionRef.version,
                    witnessContentWrap: row.wrappedContentKey)
            }
            #endif
        }

        // FAIL-LOUD (ADR-0019 Option D, #495): the WHOLE-CLICK orphan signature — this Click HAS
        // opted-in roster rows but this device holds NO group-key version for it (`held` is empty),
        // so EVERY row fails the version lookup and the Click vanishes entirely, otherwise looking
        // identical to "nobody opted in." This is the classic lost-device-identity-key symptom. It is
        // DISTINCT from #457's per-person miss (where we DO hold the key but a template won't open).
        // We do NOT flag the legitimate cases: an empty roster (no rows → nobody opted in), or "I hold
        // an older version but not THIS row's version" (that is the per-row `held[...]` miss handled
        // above and left as-is). Privacy-safe log: clickID + row count only — never key/template bytes.
        let groupKeyUnavailable = held.isEmpty && !rows.isEmpty
        if groupKeyUnavailable {
            Self.log.error(
                "Group key UNAVAILABLE for Click \(clickID, privacy: .public): \(rows.count, privacy: .public) opted-in row(s) on the wire but this device holds NO group-key version for it — its people won't be recognised here until it is re-keyed (re-join / admin re-admit). Fail-loud (ADR-0019 Option D, #495)")
            #if DEBUG || MYCLICK_DEVELOPER
            // Share-diag (#503): the device holds NO key for a Click that HAS roster rows — record the
            // orphan signature (held key nil) plus a witness wrap so a device read can compare across phones.
            ShareDiagnostic.record(
                clickID: clickID, reason: "decryptRoster.groupKeyUnavailable",
                heldKey: nil, heldVersion: nil, witnessContentWrap: rows.first?.wrappedContentKey)
            #endif
        }
        return DecryptedRoster(roster: roster, undecryptablePersonIDs: undecryptable,
                               groupKeyUnavailable: groupKeyUnavailable)
    }

    // MARK: - Guardian: recover an opted-in person's content key from a Click's roster (§6.3)

    /// Recover the CONTENT KEY of one person from a Click's roster, using the member's held group
    /// key for the row's version (PROTOCOL.md §6.3 indirection, §7.3 read). This is the exact
    /// unwrap `decryptRoster` performs internally — `BlobCrypto.unwrap(row.wrappedContentKey, under:
    /// heldGroupKey)` — but it RETURNS the recovered content key for the requested `personID`
    /// instead of opening the embedding and discarding the key. The cross-Click opt-in needs the
    /// content key itself (to re-wrap it under a DIFFERENT Click's group key), not the plaintext
    /// template, so this is its own seam rather than a flag on `decryptRoster`.
    ///
    /// **Use only with a Click the member legitimately holds the key for.** Typically the guardian's
    /// own family Click, where the child is opted in and the guardian holds the group key. The same
    /// fail-closed discipline as `decryptRoster` applies: a version this member does not hold, or a
    /// wrap it cannot open, is skipped — but if NO row yields the person's content key the method
    /// throws `RecoveryError.contentKeyNotRecovered` (fail loud), because a cross-Click opt-in that
    /// silently proceeded with no key would write nothing useful into the target Click.
    ///
    /// When the same person is wrapped under several versions (after a rotation), the NEWEST version
    /// the member holds wins — the live one a removed member cannot have — matching `decryptRoster`'s
    /// slot-preference rule (§7.3 / §9.1).
    ///
    /// > The caller owns zeroing the returned `SymmetricKey`'s influence: `SymmetricKey` is a
    /// > value type CryptoKit zeroes on deallocation, so dropping the returned key (and any copy)
    /// > after the re-wrap is sufficient; the cross-Click opt-in does exactly that in a `defer`.
    func recoverContentKey(
        personID: UUID, fromClick clickID: UUID, identity: IdentityKey
    ) async throws -> SymmetricKey {
        let held = try await fetchHeldGroupKeys(clickID: clickID, identity: identity)
        let rows = try await storagePort.fetchRosterCiphertext(clickID: clickID)

        // Prefer the content key recovered under the NEWEST version we hold (the live one). We unwrap
        // ONLY the content key — never the embedding — so this builds no plaintext template anywhere.
        // The per-row prefer-newest → unwrap-or-log-skip step is the shared `recoverContentKeyForRow`.
        var best: (version: Int, contentKey: SymmetricKey)?
        for row in rows where row.personID == personID {
            guard let recovered = recoverContentKeyForRow(
                row, held: held, existingBestVersion: best?.version,
                logLabel: "recoverContentKey",
                logSubject: "version \(held[row.groupKeyVersionID]?.version ?? 0)") else { continue }
            best = recovered
        }

        guard let recovered = best?.contentKey else {
            // Fail loud: the person isn't in the roster under any version we hold, or no wrap opened.
            // A cross-Click opt-in must NOT proceed with no content key (it would wrap nothing usable).
            throw RecoveryError.contentKeyNotRecovered(personID: personID, clickID: clickID)
        }
        return recovered
    }

    /// Why a `recoverContentKey` can refuse to proceed. Fail-loud: a cross-Click opt-in that
    /// recovered no content key must abort, never write a degenerate roster row.
    enum RecoveryError: Error, Equatable {
        /// The person was not found in the source Click's roster under any version this member holds,
        /// or every candidate wrap failed to open — there is no content key to re-wrap.
        case contentKeyNotRecovered(personID: UUID, clickID: UUID)
    }

    // MARK: - Admin: pre-rotation re-seal inputs (the names to carry over, §9.6)

    /// The admin's pre-rotation read, in a tidy shape (PROTOCOL.md §9.6; migration 0031): the Click
    /// name ciphertext under the OLD key (read once — it repeats per row) plus each active member's
    /// account_id, identity public key, and member-name ciphertext/version. The admin decrypts the
    /// names under the old key and re-seals under the new key in `rotate`.
    struct ReSealInputs: Equatable {
        let clickNameCiphertext: Data?
        let members: [RotationReSealInputEntry]
    }

    func reSealInputs(clickID: UUID) async throws -> ReSealInputs {
        let rows = try await storagePort.fetchRotationReSealInputs(clickID: clickID)
        // The Click name scalar repeats on every row; read it from the first non-nil.
        let clickName = rows.compactMap(\.clickNameCiphertext).first
        return ReSealInputs(clickNameCiphertext: clickName, members: rows)
    }

    // MARK: - Admin: recover EVERY opted-in person's content key for a Click (rotation carry-over)

    /// Recover the content key of EVERY opted-in person in a Click's roster, under the member's held
    /// group keys (PROTOCOL.md §6.3 / §7.3). This is the rotation carry-over input: the admin (a
    /// member) recovers each roster person's content key so `rotate` can re-wrap them under the new
    /// version. Like `decryptRoster` it prefers the NEWEST version held per person and is fail-closed
    /// per row (a version not held, or a wrap that won't open, is skipped), but it RETURNS the content
    /// keys instead of opening the embeddings — no plaintext template is ever built here.
    ///
    /// Returns `personID -> contentKey`. A person absent from the result (no held version, no openable
    /// wrap) is simply not carried over — they would need re-opting-in, which is the correct
    /// fail-closed posture (we never invent a content key we couldn't recover).
    func recoverAllContentKeys(clickID: UUID, identity: IdentityKey) async throws -> [UUID: SymmetricKey] {
        let held = try await fetchHeldGroupKeys(clickID: clickID, identity: identity)
        let rows = try await storagePort.fetchRosterCiphertext(clickID: clickID)
        // (person) -> (versionUsed, contentKey) — keep the content key recovered under the newest
        // version the member holds (the live one a removed member cannot have). The per-row
        // prefer-newest → unwrap-or-log-skip step is the shared `recoverContentKeyForRow`.
        var best: [UUID: (version: Int, contentKey: SymmetricKey)] = [:]
        for row in rows {
            guard let recovered = recoverContentKeyForRow(
                row, held: held, existingBestVersion: best[row.personID]?.version,
                logLabel: "recoverAllContentKeys",
                logSubject: "person \(row.personID.uuidString)") else { continue }
            best[row.personID] = recovered
        }
        return best.mapValues(\.contentKey)
    }

    // MARK: - Admin: rotate / revoke (§6.4, §6.5, §9)

    /// One active member's name carried across a rotation: the name ciphertext sealed under the OLD
    /// group key (read from `fetchRotationReSealInputs`) + the version stamp to bump to. `rotate`
    /// decrypts each under the old key and re-seals under the new one.
    struct MemberNameInput: Equatable {
        let accountID: UUID
        /// The member's name ciphertext under the OLD group key, or `nil` if the member set no name.
        let oldNameCiphertext: Data?
        /// The current `member_name_version`, or `nil` if never set; the re-seal lands at +1.
        let currentVersion: Int?
    }

    /// Rotate the Click group key on a membership change — the engine of revocation
    /// (§6.4, §9.1, §9.6). Mints a fresh group key at `expectedVersion + 1`, wraps it for the
    /// **remaining** members only (the removed member is simply absent from this list), re-wraps
    /// the roster content keys under the new key, AND re-seals the group-key-sealed PII (the Click
    /// name + each member name) under the new key. After this lands, the old version is dead: a
    /// member who held only it can decrypt nothing uploaded under the new version, and the re-sealed
    /// names open only under the new key (§9.1, §9.6). The server additionally revokes live invites
    /// and deletes the removed member's old wraps (`removedAccountID`, defence in depth).
    ///
    /// **Optimistic concurrency (§6.5).** `expectedVersion` is the version the caller
    /// believes is current. The server rejects the rotation if the live max version differs
    /// (migration 0009/0031, errcode 40001), so two admins racing serialise: the first wins, the
    /// second must refetch the current version and retry. This service does not retry
    /// automatically — it surfaces the rejection so the caller decides (a retry needs a
    /// fresh roster + re-seal read under the now-current key).
    ///
    /// **Forward-only, stated honestly (§9.3).** Rotation is forward-immediate but cannot
    /// reach backwards: photos a removed member already took and saved, or already
    /// published, **cannot be retroactively obscured** — we have no way into anyone else's
    /// photo library or feed. Rotation changes only what *future* captures recognise; it
    /// does not and cannot un-share what already left the device.
    ///
    /// The caller supplies `oldGroupKey` (the version it currently holds as a member — used ONLY to
    /// decrypt the names for re-sealing, never sent), `rosterContentKeys` (the (person, content key)
    /// pairs to carry over, obtained by decrypting the roster as a member), `clickNameCiphertext`
    /// (the Click name under the old key), and `memberNames` (each active member's name under the old
    /// key). The service never invents key material; it only re-wraps / re-seals what it is handed.
    /// A name that does not decrypt under the old key is **skipped** (fail-closed — it simply isn't
    /// carried over, and that member's name shows the id-stub until next set), never aborting the
    /// rotation: revocation must complete even if one name is unreadable.
    @discardableResult
    func rotate(
        clickID: UUID,
        expectedVersion: Int,
        oldGroupKey: GroupKey,
        remainingMembers: [(accountID: UUID, identityPublicKey: P256.KeyAgreement.PublicKey)],
        rosterContentKeys: [(personID: UUID, contentKey: SymmetricKey)],
        clickNameCiphertext: Data?,
        memberNames: [MemberNameInput],
        removedAccountID: UUID?
    ) async throws -> DistributedGroupKey {
        let newVersion = expectedVersion + 1
        let newKey = GroupKey.generate()

        // Wrap the new key for each remaining member (the removed member is absent → never
        // receives it → is locked out, §9.1).
        let memberWraps = try remainingMembers.map { member in
            GroupKeyMemberWrap(
                accountID: member.accountID,
                wrappedGroupKey: try KeyWrap.wrap(newKey.symmetricKey, under: member.identityPublicKey))
        }

        // Re-wrap each roster content key under the new group key (carry-over). Cheap: the
        // small content keys are re-wrapped, never the kilobyte embeddings (§6.3).
        let rewrapped = try rosterContentKeys.map { entry in
            GroupRewrappedContentKey(
                personID: entry.personID,
                wrappedContentKey: try BlobCrypto.wrap(entry.contentKey, under: newKey.symmetricKey))
        }

        // Re-seal the GROUP-KEY-SEALED PII under the new key (§9.6). Each field is decrypted under
        // the OLD key and re-sealed under the NEW key. A field that doesn't decrypt is skipped (left
        // to fail closed on read until next set) — never a reason to abort revocation.
        let reSealedClickName: Data? = clickNameCiphertext.flatMap { ct in
            guard let plaintext = try? BlobCrypto.open(ct, with: oldGroupKey.symmetricKey),
                  let resealed = try? BlobCrypto.seal(plaintext, with: newKey.symmetricKey) else {
                Self.log.error("Rotation: Click name failed to re-seal under new version; skipping (fail-closed).")
                return nil
            }
            return resealed
        }
        let reSealedMembers: [MemberNameReSealEntry] = memberNames.compactMap { input in
            guard let ct = input.oldNameCiphertext, !ct.isEmpty else { return nil } // no name set → nothing to carry
            guard let plaintext = try? BlobCrypto.open(ct, with: oldGroupKey.symmetricKey),
                  let resealed = try? BlobCrypto.seal(plaintext, with: newKey.symmetricKey) else {
                Self.log.error("Rotation: a member name failed to re-seal under new version; skipping (fail-closed).")
                return nil
            }
            return MemberNameReSealEntry(
                accountID: input.accountID,
                nameCiphertext: resealed,
                nameVersion: (input.currentVersion ?? 0) + 1)
        }

        let versionID = try await storagePort.rotateGroupKey(
            clickID: clickID,
            expectedVersion: expectedVersion,
            newVersion: newVersion,
            memberWraps: memberWraps,
            rewrappedContentKeys: rewrapped,
            nameReseals: GroupNameReSeals(clickNameCiphertext: reSealedClickName, members: reSealedMembers),
            removedAccountID: removedAccountID)
        // Thread the freshly-minted key out so the caller can escrow it under the vault key (ADR-0019
        // Option B): without this, an escrow-on-rotation would back up a stale version and recovery
        // would re-wrap the wrong (superseded) key.
        return DistributedGroupKey(versionID: versionID, version: newVersion, newGroupKey: newKey)
    }

    // MARK: - Member/Admin: shared per-row content-key recovery (§6.3 / §7.3 / §9.1)

    /// The per-row "prefer-newest-held-version → unwrap-or-log-skip" step shared by
    /// `recoverContentKey` (one person) and `recoverAllContentKeys` (every person). Given one
    /// roster row, the held-version map, and the best version already recovered for this row's
    /// person (`nil` if none yet), it returns the freshly-recovered `(version, contentKey)` when
    /// this row wins, or `nil` when the row is SKIPPED. It skips — behaviour-identical to the two
    /// callers — in exactly three cases, in order:
    ///   1. the row's version is not held (legit "not distributed to me", §9.1);
    ///   2. an equal-or-newer version was already recovered for this person (prefer-newest, §7.3);
    ///   3. the content-key wrap won't open (fail-closed) — logged WHY first (#613), never a bare
    ///      `try?`, so a transient runtime error is distinguishable from a genuine AES-GCM auth
    ///      failure in the device log.
    ///
    /// `logLabel` is the caller's method name; `logSubject` is its privacy-safe subject descriptor
    /// (already `.public` non-sensitive: a version int for the single-person path, a person UUID for
    /// the all-persons path). Both are interpolated `.public`, preserving each caller's original
    /// log line and privacy posture exactly — never key or wrap bytes.
    private func recoverContentKeyForRow(
        _ row: RosterCiphertextEntry,
        held: [UUID: GroupKeyVersionRef],
        existingBestVersion: Int?,
        logLabel: String,
        logSubject: String
    ) -> (version: Int, contentKey: SymmetricKey)? {
        guard let versionRef = held[row.groupKeyVersionID] else { return nil } // version not held
        if let existingVersion = existingBestVersion, existingVersion >= versionRef.version { return nil }
        let ck: SymmetricKey
        do {
            ck = try BlobCrypto.unwrap(row.wrappedContentKey, under: versionRef.key.symmetricKey)
        } catch {
            Self.log.error(
                "\(logLabel, privacy: .public): content-key unwrap failed for \(logSubject, privacy: .public); skipping (fail-closed). wrapBytes=\(row.wrappedContentKey.count, privacy: .public) error=\(String(describing: error), privacy: .public)")
            return nil
        }
        return (versionRef.version, ck)
    }

    private struct ContentKeyCacheKey: Hashable {
        let personID: UUID
        let versionID: UUID
    }

    private struct SlotKey: Hashable {
        let personID: UUID
        let templateIndex: Int
    }
}
