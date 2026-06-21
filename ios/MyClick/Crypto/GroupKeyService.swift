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
struct DistributedGroupKey: Equatable {
    let versionID: UUID
    let version: Int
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
        return DistributedGroupKey(versionID: versionID, version: version)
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
    /// nothing (§9.1). Returns personID → its plaintext templates (in slot order).
    ///
    /// > The caller owns the §7.3 zeroing of the returned plaintext at session end — this
    /// > service hands back the decrypted roster; it does not retain it.
    func decryptRoster(clickID: UUID, identity: IdentityKey) async throws -> [UUID: [Data]] {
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

        for row in rows {
            guard let versionRef = held[row.groupKeyVersionID] else {
                continue   // this member does not hold the row's version → cannot decrypt it
            }
            let slotKey = SlotKey(personID: row.personID, templateIndex: row.templateIndex)
            // Skip a row we already covered with a newer (or equal) version.
            if let existing = bestSlot[slotKey], existing.version >= versionRef.version { continue }

            let cacheKey = ContentKeyCacheKey(personID: row.personID, versionID: row.groupKeyVersionID)
            let contentKey: SymmetricKey
            if let cached = contentKeyCache[cacheKey] {
                contentKey = cached
            } else {
                guard let ck = try? BlobCrypto.unwrap(row.wrappedContentKey, under: versionRef.key.symmetricKey) else {
                    continue   // a wrap we hold the version for but cannot open → skip, fail-closed
                }
                contentKeyCache[cacheKey] = ck
                contentKey = ck
            }
            guard let plaintext = try? BlobCrypto.open(row.embeddingCiphertext, with: contentKey) else {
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
        return roster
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
        var best: (version: Int, contentKey: SymmetricKey)?
        for row in rows where row.personID == personID {
            guard let versionRef = held[row.groupKeyVersionID] else { continue } // version not held
            if let existing = best, existing.version >= versionRef.version { continue }
            guard let ck = try? BlobCrypto.unwrap(row.wrappedContentKey, under: versionRef.key.symmetricKey) else {
                continue // a wrap we hold the version for but cannot open → skip, fail-closed
            }
            best = (versionRef.version, ck)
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

    // MARK: - Admin: rotate / revoke (§6.4, §6.5, §9)

    /// Rotate the Click group key on a membership change — the engine of revocation
    /// (§6.4, §9.1). Mints a fresh group key at `expectedVersion + 1`, wraps it for the
    /// **remaining** members only (the removed member is simply absent from this list), and
    /// re-wraps the roster content keys under the new key. After this lands, the old version
    /// is dead: a member who held only it can decrypt nothing uploaded under the new version
    /// (§9.1). The removed member's old key is never reachable into — see the forward-only
    /// note below.
    ///
    /// **Optimistic concurrency (§6.5).** `expectedVersion` is the version the caller
    /// believes is current. The server rejects the rotation if the live max version differs
    /// (migration 0009, errcode 40001), so two admins racing serialise: the first wins, the
    /// second must refetch the current version and retry. This service does not retry
    /// automatically — it surfaces the rejection so the caller decides (a retry needs a
    /// fresh roster read under the now-current key).
    ///
    /// **Forward-only, stated honestly (§9.3).** Rotation is forward-immediate but cannot
    /// reach backwards: photos a removed member already took and saved, or already
    /// published, **cannot be retroactively obscured** — we have no way into anyone else's
    /// photo library or feed. Rotation changes only what *future* captures recognise; it
    /// does not and cannot un-share what already left the device.
    ///
    /// The caller supplies `rosterContentKeys` — the (person, content key) pairs to carry
    /// over — which it obtained by decrypting the roster as a member (the admin is a member,
    /// so it already holds these). The service never invents content keys; it only re-wraps
    /// the ones handed to it.
    @discardableResult
    func rotate(
        clickID: UUID,
        expectedVersion: Int,
        remainingMembers: [(accountID: UUID, identityPublicKey: P256.KeyAgreement.PublicKey)],
        rosterContentKeys: [(personID: UUID, contentKey: SymmetricKey)]
    ) async throws -> DistributedGroupKey {
        // TODO (leave/remove feature, NOT yet shipped — rotate() has no production caller): this
        // re-wraps member keys + roster content keys under the new group-key version, but it does NOT
        // re-seal the GROUP-KEY-SEALED PII fields under the new version. After a rotation those fields
        // would open under the OLD version and FAIL-CLOSED (no leak, just a missing value for members)
        // until re-sealed. When the leave/remove feature lands, rotation MUST also re-seal, under the
        // new version, as first-class steps of the same flow:
        //   * click.name_ciphertext                (migration 0023);
        //   * membership.member_name_ciphertext     (migration 0027 — each remaining member's own name;
        //     bump member_name_version too) — each member re-seals their OWN name (the admin can't seal
        //     a member's name for them), so the rotation flow must prompt/queue each member's re-seal;
        //   * invite.inviter_name_ciphertext        (migration 0027 — any still-live invite's inviter
        //     name) — and, more simply, a rotation may just revoke outstanding invites so stale
        //     inviter-name ciphertexts never need carrying over.
        // (The pending-name field is sealed under the inviter IDENTITY PUBKEY, NOT the group key, so it
        // is unaffected by rotation; the self display name is under the VAULT key, also unaffected.)
        // Documented in docs/data-model.md §9.6 (group-key rotation re-seal obligation).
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

        let versionID = try await storagePort.rotateGroupKey(
            clickID: clickID,
            expectedVersion: expectedVersion,
            newVersion: newVersion,
            memberWraps: memberWraps,
            rewrappedContentKeys: rewrapped)
        return DistributedGroupKey(versionID: versionID, version: newVersion)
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
