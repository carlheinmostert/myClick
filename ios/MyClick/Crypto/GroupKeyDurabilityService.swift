import Foundation
import CryptoKit
import os

/// Group-key durability across identity-key loss (ADR-0019 Option B; PROTOCOL.md §3.1/§10, §6.2).
///
/// ## The problem this closes
///
/// The account identity key is Secure-Enclave-bound and is NEVER escrowed (`IdentityKeyStore`
/// persists it with `kSecAttrSynchronizable = false`). On reinstall or sign-out a FRESH identity key
/// is minted, so every `group_key_wrap` sealed to the OLD identity key is orphaned: the device can no
/// longer unwrap the Click's group key, the roster fails to decrypt, and a peer Click silently stops
/// recognising. (Option D surfaces this — `decryptRoster` sets `groupKeyUnavailable`; the
/// orphaned-Click banner.) The account's own family survives only because the VAULT key IS escrowed
/// to iCloud Keychain (`VaultKeyStore` persists with `kSecAttrSynchronizable = true`).
///
/// ## The fix (Option B): escrow the group key under the vault key, recover + re-wrap on loss
///
/// For Clicks the account OWNS / ADMINISTERS, additionally escrow the group key UNDER THE VAULT KEY:
/// seal `groupKey.symmetricKey` with `VaultCryptoService.wrapContentKeyUnderVault` and store the
/// ciphertext server-side keyed by (account, version) (`put_group_key_vault_wrap`, migration 0054). On
/// identity-key loss the client recovers the vault key from iCloud, unseals the group key, and
/// RE-WRAPS it under the fresh identity key via the existing `distribute_group_key` path — no new
/// wrapping scheme, no new primitive. The seal reuses the exact AES-256-GCM the per-person content-key
/// vault wrap already uses (`VaultCryptoService`); the re-wrap reuses `GroupKeyService`'s
/// distribute-current path (ECIES over P-256 via `KeyWrap`).
///
/// ## Two postures, deliberately different
///
///   * **Backup** is BEST-EFFORT and FAIL-LOUD-*LOGGED*: it must NEVER throw into the caller or block
///     a user flow (click-create / admit / rotation must complete even if the durability write fails;
///     the next backup or a manual re-key heals it). A failure is logged at `.error` so a device read
///     can pinpoint it — never silently swallowed.
///   * **Recovery** logs per-Click / per-version outcomes and is idempotent — safe to run on every
///     sign-in. `distribute_group_key` is admin-gated server-side, so recovery only SUCCEEDS for Clicks
///     the account administers (the Option B scope); a non-admin Click's re-wrap is rejected and logged
///     + skipped gracefully (the account was never the durability owner for it).
struct GroupKeyDurabilityService {
    private let storagePort: StoragePort
    private let vaultCrypto: VaultCryptoService

    private static let log = Logger(subsystem: "camera.myclick", category: "GroupKeyDurability")

    init(storagePort: StoragePort, vaultCrypto: VaultCryptoService) {
        self.storagePort = storagePort
        self.vaultCrypto = vaultCrypto
    }

    // MARK: - Backup (best-effort, fail-loud-LOGGED, never throws)

    /// Escrow one group-key version under the account's vault key (ADR-0019 Option B). Best-effort:
    /// any failure is logged at `.error` and swallowed — this must NEVER block click-create / admit /
    /// rotation, and a transient failure is healed by the next backup. The seal is AES-256-GCM under
    /// the vault key (`VaultCryptoService.wrapContentKeyUnderVault`); the server stores opaque bytes.
    ///
    /// - Parameters:
    ///   - groupKey: the group-key material to escrow (the SAME key distributed to members).
    ///   - versionID: the `group_key_version` row id the wrap is keyed to (server-assigned).
    ///   - clickID: the Click the key belongs to (for the log line only; the server resolves the
    ///     Click from the version).
    func backUpGroupKey(_ groupKey: GroupKey, versionID: UUID, clickID: UUID) async {
        do {
            let sealed = try vaultCrypto.wrapContentKeyUnderVault(groupKey.symmetricKey)
            try await storagePort.putGroupKeyVaultWrap(groupKeyVersionID: versionID, wrappedGroupKey: sealed)
        } catch {
            // FAIL-LOUD-LOGGED, never thrown: the user flow already completed; durability is a
            // best-effort add. Privacy-safe — ids + error only, never key/wrap bytes.
            Self.log.error(
                "Group-key vault escrow (backup) FAILED for Click \(clickID, privacy: .public) version \(versionID, privacy: .public); the user flow continues but this key is not yet durable across identity-key loss — will heal on next backup. error=\(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Recovery + re-wrap (idempotent; logs per-Click outcomes)

    /// Recover EVERY escrowed group-key version for a Click and re-wrap each under the account's FRESH
    /// identity key (ADR-0019 Option B). Run on sign-in for a Click the device holds NO current group
    /// key for (`heldGroupKeyVersion == nil`) but has a vault wrap — the identity-key-loss signature.
    ///
    /// For each escrowed version: unseal the group key with the recovered vault key, VALIDATE it opens
    /// the Click's content (issue #502 — see below), re-wrap it under the fresh identity public key, and
    /// `distribute_group_key` it to SELF (one member wrap, at the version's own number —
    /// `distribute_group_key` upserts per (version, account), so this leaves every other member
    /// untouched). ALL versions are iterated (rotation history), so after a rotation the LATEST version
    /// — the one the roster is sealed under — is recovered too.
    ///
    /// **Validate-before-overwrite (issue #502).** `distribute_group_key` upserts the self-wrap, so a
    /// recovery pass that re-wrapped a DIVERGENT escrowed key (bytes that unseal cleanly under the vault
    /// key but are NOT the key the Click's content was sealed under) would REPLACE a working self-wrap
    /// with one the device "holds" yet which decrypts NOTHING — silently dropping the Click's people from
    /// recognition (field-proven: peer Click held v1, 10 rows on the wire, 0 decrypted). So before the
    /// upsert, the unsealed key is checked against a roster content wrap for that version (`validate`):
    /// AES-GCM is authenticated, so a wrong key throws. A version that does NOT validate is logged loud
    /// and SKIPPED — never overwritten. A best-effort durability pass must never replace a self-wrap with
    /// an unverified one. The happy path is unaffected: a correct escrow validates and recovers; only a
    /// divergent one is blocked (a version with no opted-in content to witness is treated as validated,
    /// so the genuine wipe-recovery case — held key lost, correct escrow, roster not yet synced — still
    /// recovers).
    ///
    /// Idempotent: re-running just re-writes the same self-wrap (an upsert). `distribute_group_key` is
    /// admin-gated server-side, so this only SUCCEEDS for Clicks the account administers — the Option B
    /// scope; a non-admin Click's re-wrap throws and is logged + skipped, never fatal.
    ///
    /// - Parameters:
    ///   - clickID: the Click to recover.
    ///   - accountID: the account re-wrapping for itself (the sole member wrap target).
    ///   - identityPublicKey: the FRESH identity public key the group key is re-wrapped under.
    /// - Returns: the number of versions successfully validated, recovered + re-wrapped (0 when there is
    ///   nothing escrowed, every re-wrap was rejected — e.g. a non-admin Click — or every escrow was
    ///   divergent and skipped by the issue-#502 validation).
    @discardableResult
    func recoverAndReWrap(
        clickID: UUID, accountID: UUID, identityPublicKey: P256.KeyAgreement.PublicKey
    ) async -> Int {
        let wraps: [GroupKeyVaultWrapEntry]
        do {
            wraps = try await storagePort.fetchMyGroupKeyVaultWraps(clickID: clickID)
        } catch {
            Self.log.error(
                "Group-key vault recovery: fetch FAILED for Click \(clickID, privacy: .public); skipping. error=\(String(describing: error), privacy: .public)")
            return 0
        }
        if wraps.isEmpty {
            // Nothing escrowed for this Click — not an error, just out of Option B's scope (e.g. a Click
            // the account merely joined, whose admin owns the durability). Caller already filtered to
            // "no held key"; an empty escrow here means there is simply nothing to recover.
            return 0
        }

        // VALIDATE-BEFORE-OVERWRITE (issue #502). Read the Click's roster ciphertext ONCE so each
        // escrowed version can be checked against the content it claims to open. A divergent escrow —
        // bytes that unseal to a group key that is NOT the one the content was sealed under — would
        // otherwise be re-wrapped under the fresh identity and INSTALLED as a wrap the device "holds"
        // (`heldGroupKeyVersion != nil`) yet which decrypts NOTHING, silently dropping the Click's
        // people from recognition. The roster's per-version `wrappedContentKey` is the proof: AES-GCM
        // is authenticated, so unwrapping it with the recovered key THROWS when the key is wrong. A
        // version with no roster content wrap to test against (an empty / not-yet-opted-in Click) is
        // recovered as before — there is nothing it could be silently breaking, and a best-effort
        // durability pass must not refuse the genuine wipe-recovery case for lack of a witness.
        let rosterRows: [RosterCiphertextEntry]
        do {
            rosterRows = try await storagePort.fetchRosterCiphertext(clickID: clickID)
        } catch {
            // The witness read failed — we cannot prove the escrow is safe to install, so the
            // conservative choice for a best-effort pass is to SKIP the whole Click this sign-in
            // rather than risk overwriting a working wrap with an unvalidated one. It heals next pass.
            Self.log.error(
                "Group-key vault recovery: roster read (the validate-before-overwrite witness) FAILED for Click \(clickID, privacy: .public); skipping recovery this pass to avoid installing an unvalidated key. error=\(String(describing: error), privacy: .public)")
            return 0
        }

        var recovered = 0
        for wrap in wraps {
            do {
                // 1. Unseal the group key with the iCloud-recovered vault key (AES-256-GCM).
                let groupKey = try vaultCrypto.unwrapContentKeyFromVault(wrap.wrappedGroupKey)
                // 2. VALIDATE the unsealed key against the Click's content BEFORE overwriting anything
                //    (issue #502). If this version has a roster content wrap, the recovered key MUST
                //    open it (authenticated AES-GCM throws on a wrong key); a divergent escrow is
                //    detected here and the overwrite is SKIPPED — never replace a self-wrap with one we
                //    cannot prove decrypts the content. A version with no content wrap to witness is
                //    treated as validated (nothing to break — the genuine wipe-recovery case).
                guard validate(recoveredKey: groupKey, forVersionID: wrap.groupKeyVersionID, against: rosterRows, clickID: clickID) else {
                    continue
                }
                // 3. Re-wrap it under the FRESH identity public key (ECIES over P-256 — only this
                //    device's new Secure Enclave key can unwrap it henceforth).
                let reWrapped = try KeyWrap.wrap(groupKey, under: identityPublicKey)
                // 4. Distribute the re-wrap to SELF at the version's own number. `distribute_group_key`
                //    upserts per (version, account), so this replaces only this account's wrap for the
                //    version and leaves every other member untouched. Admin-gated server-side.
                try await storagePort.distributeGroupKey(
                    clickID: clickID,
                    version: wrap.version,
                    memberWraps: [GroupKeyMemberWrap(accountID: accountID, wrappedGroupKey: reWrapped)])
                recovered += 1
            } catch {
                // Per-version fail-loud-logged + skip: a non-admin Click's re-wrap is rejected here
                // (correct — the account isn't the durability owner), and a single bad version must not
                // abort recovery of the others. Privacy-safe — ids + error only.
                Self.log.error(
                    "Group-key vault recovery: re-wrap of Click \(clickID, privacy: .public) version \(wrap.version, privacy: .public) FAILED (likely not an admin of this Click, or vault unseal failed); skipping. error=\(String(describing: error), privacy: .public)")
            }
        }

        if recovered > 0 {
            Self.log.info(
                "Group-key vault recovery: re-wrapped \(recovered, privacy: .public) version(s) for Click \(clickID, privacy: .public) under the fresh identity key — its people are recognisable here again (ADR-0019 Option B).")
        }
        return recovered
    }

    /// Prove a recovered (escrow-unsealed) group key actually OPENS the Click's content before it is
    /// installed (issue #502). The roster carries, per opted-in person, that person's content key
    /// wrapped under the group-key version (`RosterCiphertextEntry.wrappedContentKey`). For the version
    /// being recovered, attempt to unwrap one such content wrap with the recovered key: AES-256-GCM is
    /// authenticated, so a key whose BYTES diverge from the one the content was sealed under makes
    /// `BlobCrypto.unwrap` THROW. That throw is exactly the field-proven failure — an escrow that
    /// unseals to a key the device "holds" yet which decrypts nothing.
    ///
    /// Returns:
    ///   * `true`  — at least one content wrap for this version opened cleanly (the key is correct), OR
    ///               there is NO content wrap for this version to test against (an empty / not-yet-
    ///               opted-in Click). The no-witness case is treated as validated deliberately: there is
    ///               nothing the install could silently break, and refusing the genuine wipe-recovery
    ///               case (held key lost, correct escrow, roster yet to sync) would defeat Option B.
    ///   * `false` — this version HAS content wraps but NONE opened with the recovered key (a divergent
    ///               escrow). Logged loud; the caller must SKIP the overwrite, leaving the existing
    ///               (working, if any) self-wrap in place.
    private func validate(
        recoveredKey: SymmetricKey, forVersionID versionID: UUID,
        against rosterRows: [RosterCiphertextEntry], clickID: UUID
    ) -> Bool {
        // The content wraps the roster carries FOR THIS VERSION — the only witnesses the recovered key
        // must be able to open. Distinct wraps suffice (one per opted-in person); we de-dup so a
        // multi-slot person doesn't inflate the witness count.
        var contentWrapsForVersion: [Data] = []
        var seen = Set<Int>()
        for row in rosterRows where row.groupKeyVersionID == versionID {
            let fingerprint = row.wrappedContentKey.hashValue
            if seen.insert(fingerprint).inserted { contentWrapsForVersion.append(row.wrappedContentKey) }
        }
        if contentWrapsForVersion.isEmpty {
            // No witness for this version — nothing to silently break. Treat as validated (the genuine
            // wipe-recovery case: the device lost its held key, the escrow is correct, and the roster
            // simply has no opted-in person under this version yet).
            return true
        }
        for wrappedContentKey in contentWrapsForVersion {
            // Authenticated AES-GCM: a correct key opens this; a divergent one throws.
            if (try? BlobCrypto.unwrap(wrappedContentKey, under: recoveredKey)) != nil {
                return true
            }
        }
        // EVERY content wrap for this version failed to open with the recovered key — the escrow's
        // unsealed bytes DIVERGE from the key the content was sealed under (issue #502). Do NOT install
        // it: replacing a working self-wrap with this would make the device "hold" a key that decrypts
        // nothing, silently dropping the Click's people. Privacy-safe — ids + count only.
        Self.log.error(
            "Group-key vault recovery: the escrowed key for Click \(clickID, privacy: .public) version-id \(versionID, privacy: .public) does NOT decrypt this version's content (\(contentWrapsForVersion.count, privacy: .public) roster content wrap(s) tested, none opened) — a DIVERGENT escrow (issue #502). Refusing to overwrite the existing wrap with an unvalidated key; skipping this version. The Click keeps whatever working wrap it already has.")
        return false
    }
}
