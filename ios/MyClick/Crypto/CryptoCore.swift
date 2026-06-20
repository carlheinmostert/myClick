import Foundation
import CryptoKit

/// The owner-path crypto composition root (PROTOCOL.md §3, §4, §10).
///
/// `CryptoCore` is the single seam the app's enrolment flow calls. It owns the three things
/// the owner path needs and wires them together:
///   * the **identity key** (Secure Enclave P-256, §3.1) — minted/loaded and its public key
///     published as the wrap target;
///   * the **vault key** (AES-256, escrowed to iCloud Keychain, §3.2/§10) — minted/loaded
///     and recoverable;
///   * the **Storage Port** (data-model §2) — over which only opaque ciphertext + ids flow.
///
/// It deliberately covers **only the owner / vault-key path** (Slice 3). The per-Click
/// group-key ratchet — distributing/rotating a group key and wrapping a content key under
/// it for multi-member sharing — is **Slice 4**; the seams are marked below and in
/// `StoragePort` / `VaultCryptoService`.
final class CryptoCore {
    // `var` (not `let`) only so `repoint(...)` can swap which account's Keychain tags these
    // stores key on (the DEBUG multi-account switcher). Production never calls `repoint`, so
    // these are written exactly once at init and behave identically to the old `let`.
    private var identityKeyStore: IdentityKeyStore
    private var vaultKeyStore: VaultKeyStore
    private let storagePort: StoragePort

    private var identityKey: IdentityKey?
    private var vaultKey: VaultKey?

    init(identityKeyStore: IdentityKeyStore = IdentityKeyStore(),
         vaultKeyStore: VaultKeyStore = VaultKeyStore(),
         storagePort: StoragePort) {
        self.identityKeyStore = identityKeyStore
        self.vaultKeyStore = vaultKeyStore
        self.storagePort = storagePort
    }

    /// Re-point this core at a DIFFERENT account's identity + vault keys, IN PLACE, returning the
    /// new account's identity **public key** (the same value `bootstrap()` returns).
    ///
    /// This is the crypto half of the DEBUG multi-account switcher: one physical phone holds N
    /// signed-in accounts, each with its OWN Secure-Enclave identity key under a distinct Keychain
    /// tag, and switching the active account must swap which key the enrolment / roster paths use.
    /// Doing it in place — mutating this instance rather than constructing a fresh `CryptoCore` —
    /// is deliberate: `Backend.provisioner` and `Backend.enrolmentWriter` capture THIS instance by
    /// reference, so a re-point is visible to them with no re-wiring. A fresh instance would leave
    /// those holding the old account's keys.
    ///
    /// It swaps the two stores, clears the cached keys (so the next read can't serve the old
    /// account's key), and re-runs the same load-or-create the `bootstrap()` does — so on a real
    /// device each account's identity key is minted in / loaded from the Secure Enclave under its
    /// own tag (on the simulator, the software-key fallback, under its own tag).
    ///
    /// **Production is unaffected.** The single legacy account never calls this; it keeps the bare
    /// tags it was minted under. Only the DEBUG switcher calls `repoint`, only for ADDITIONAL
    /// accounts on suffixed tags.
    ///
    /// **Fail loud.** Any error from the new stores' load-or-create propagates; nothing is
    /// swallowed (CLAUDE.md "no silent fallbacks"). On a throw the caller must treat the switch as
    /// failed — the cached keys are cleared first, so a failed re-point leaves the core unbootstrapped
    /// rather than silently still serving the previous account's key.
    @discardableResult
    func repoint(identityKeyStore: IdentityKeyStore, vaultKeyStore: VaultKeyStore) throws -> Data {
        self.identityKeyStore = identityKeyStore
        self.vaultKeyStore = vaultKeyStore
        // Drop the previous account's cached keys BEFORE the new load, so a throw can never leave
        // the old account's key cached and quietly serving the wrong account.
        self.identityKey = nil
        self.vaultKey = nil
        return try bootstrap()
    }

    /// Establish (or load) the account's identity key and vault key, returning the identity
    /// **public key** to publish via `publish_identity_key`. Idempotent: subsequent calls
    /// return the same already-established key. On a new device this mints a fresh identity
    /// key (§10.2) and recovers the escrowed vault key from iCloud Keychain.
    @discardableResult
    func bootstrap() throws -> Data {
        let identity = try identityKeyStore.loadOrCreate()
        self.identityKey = identity
        self.vaultKey = try vaultKeyStore.loadOrCreate()
        return identity.publicKeyData
    }

    /// The vault-side content-key service, bound to the established vault key.
    func vaultCrypto() throws -> VaultCryptoService {
        guard let vaultKey else { throw CryptoCoreError.notBootstrapped }
        return VaultCryptoService(vaultKey: vaultKey)
    }

    /// The account's **own** identity public key, as a CryptoKit wrap target (§3.1). This is
    /// the already-bootstrapped key — it is never re-minted here; `bootstrap()` must have run
    /// first (the provisioner calls it before this). Returned so the group-key ratchet can
    /// wrap the Click group key under self when self is the sole initial member (Slice 1).
    /// Throws `notBootstrapped` if called before `bootstrap()` — fail loud, never a fresh key.
    func ownIdentityPublicKey() throws -> P256.KeyAgreement.PublicKey {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        return identityKey.publicKey
    }

    /// Enrol an owned person: seal their whole template set under ONE fresh content key
    /// (§4.3, §6.3), wrap that content key under the vault key, and push the opaque
    /// ciphertexts + the single wrap across the Storage Port (§4.1 steps 7–8). The
    /// plaintext templates are never written and never cross the port.
    ///
    /// The caller is responsible for the §4.6 zeroing of the in-memory plaintext templates
    /// after this returns (the crops/embeddings are the enrolment session's, not the
    /// crypto core's, to hold).
    ///
    /// Returns the person's **vault-wrapped content key** — the owner-private wrap the server
    /// also stored. A caller that immediately opts the same person into a Click (Slice 2's
    /// enrol-and-opt-in dual write) passes this straight to `optInOwnedPerson(...)` so the
    /// `.group` wrap is the SAME content key, never a re-minted one — "one embedding, many
    /// locks" (§3 / §6.3). `@discardableResult` so existing callers that only enrol are
    /// unaffected.
    @discardableResult
    func enrolOwnedPerson(
        personID: UUID, templates: [Data], modelVersion: String
    ) async throws -> Data {
        let sealed = try vaultCrypto().sealTemplateSet(templates)
        try await storagePort.storeOwnedTemplateSet(
            personID: personID,
            templateCiphertexts: sealed.templateCiphertexts,
            wrappedContentKey: sealed.wrappedContentKey,
            modelVersion: modelVersion)
        // When the person is opted into a Click, the guardian additionally writes the
        // `.group` wrap of this same content key via `optInOwnedPerson(...)` below (§6.3).
        // The owner-side vault wrap stored here is unchanged; only the outer group wrap is
        // added. The content key is recovered from this vault wrap at opt-in time, so it is
        // never re-minted — "one embedding, many locks" (§3 / §6.3).
        return sealed.wrappedContentKey
    }

    /// The newest Click group-key version this account currently holds for `clickID`, or `nil`
    /// when it holds none (PROTOCOL.md §7.3). Recovers the held versions with the account's own
    /// bootstrapped identity key — the private half performs the ECDH on the Secure Enclave —
    /// and returns the highest-generation one (the live version a removed member cannot have).
    ///
    /// This is the held-group-key fetch the guardian opt-in needs: the active Click's group-key
    /// version under which a freshly-enrolled owned person's content key is re-wrapped, so the
    /// person enters the Click's recognition roster. `bootstrap()` must have run first (the
    /// account's identity key is required); throws `notBootstrapped` otherwise — fail loud.
    func heldGroupKeyVersion(forClick clickID: UUID) async throws -> GroupKeyVersionRef? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        let held = try await groupKeyService().fetchHeldGroupKeys(clickID: clickID, identity: identityKey)
        // Prefer the newest generation the member holds (the live one; §7.3 / §9.1).
        return held.values.max { $0.version < $1.version }
    }

    /// Decrypt a Click's opted-in roster into the plaintext templates this account matches
    /// against (PROTOCOL.md §7.3) — the Slice-3 camera read. Recovers the held group keys
    /// with the account's own bootstrapped identity key (its private half performs the ECDH;
    /// on a Secure Enclave device the scalar never leaves the chip) and hands back
    /// `personID -> plaintext 2048-byte template blobs` (in slot order).
    ///
    /// This is the camera-roster counterpart of `heldGroupKeyVersion`: the recognition path
    /// needs the DECRYPTED roster, not just a version ref, and the account's identity key is
    /// held privately here — so this seam exposes the decrypt without ever surfacing the
    /// private key. `bootstrap()` must have run first; throws `notBootstrapped` otherwise —
    /// fail loud, never a fresh key (so a missed bootstrap reads as fail-closed downstream,
    /// never as an unexpected key that could decrypt the wrong thing).
    ///
    /// FAIL-CLOSED: a decrypt this account cannot perform (no held key for a row's version, a
    /// wrap it cannot open) simply yields no template for that row — a removed member, holding
    /// only a dead version, recovers nothing (§9.1). The caller owns the §7.3 zeroing of the
    /// returned plaintext when it is done with it.
    func decryptRoster(clickID: UUID) async throws -> [UUID: [Data]] {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        return try await groupKeyService().decryptRoster(clickID: clickID, identity: identityKey)
    }

    /// The Slice-4 group-key ratchet, bound to the same Storage Port (§6).
    func groupKeyService() -> GroupKeyService {
        GroupKeyService(storagePort: storagePort)
    }

    // MARK: - Guardian: opt an owned person into a Click (§6.3)

    /// Opt an owned person into a Click: add the `.group` wrap of this person's existing
    /// content key, under the Click's group key (§6.3). The owner already holds the person's
    /// content key wrapped under their vault key (written at enrolment); this recovers it with
    /// the vault key and re-wraps it under the group key — the embedding and content key are
    /// unchanged, only the outer wrap is added (§6.3 "one embedding, many locks").
    ///
    /// `vaultWrappedContentKey` is the person's vault-wrapped content key (the owner-private
    /// wrap the owner can fetch back for their own person); `groupKeyVersion` names the Click
    /// group-key version and its key (the guardian obtained the key as a member of the Click).
    func optInOwnedPerson(
        personID: UUID,
        vaultWrappedContentKey: Data,
        groupKeyVersion: GroupKeyVersionRef
    ) async throws {
        // Recover the person's content key with the vault key (never re-minted, §6.3).
        let contentKey = try vaultCrypto().unwrapContentKeyFromVault(vaultWrappedContentKey)
        try await groupKeyService().optInPerson(
            personID: personID,
            contentKey: contentKey,
            groupKeyVersion: groupKeyVersion)
    }

    // MARK: - Guardian: re-sync an owned person's templates after their looks change (§6.3)

    /// Re-seal and re-store an owned person's CURRENT template set after their looks changed (a
    /// look added / removed / re-captured post-enrolment), keeping the SAME content key so the
    /// vault wrap and every Click group wrap already on the server keep opening the new ciphertexts
    /// (§6.3 "one embedding, many locks"). The embedding ciphertexts are replaced in place; no new
    /// content key is minted and no wrap is re-written — only the templates change.
    ///
    /// How the content key is recovered: the person is already opted into `clickID` (their family
    /// Click), so their content key is on the server wrapped under that Click's group key. We
    /// recover it with the account's held group key — the exact unwrap the camera roster read uses
    /// — and re-seal the new templates under it. Recovering from the Click roster (rather than the
    /// vault wrap) reuses `recoverContentKey`, which already exists and is exercised by the
    /// cross-Click opt-in; family-6 has no "fetch my own vault wrap" read, so this is the available
    /// recovery seam, and it yields the identical content key ("one embedding, many locks").
    ///
    /// Ordering matters: the content key is recovered from the Click roster, which the server joins
    /// on the person's CURRENT embedding rows (`fetch_roster_ciphertext`). So the recovery must run
    /// BEFORE the stale slots are cleared — clearing first would empty the roster and the recovery
    /// would find no content key. The caller supplies the clear as `clearStaleSlots`, which this
    /// method invokes in the correct window: AFTER the content key is recovered and the new
    /// templates are re-sealed, but BEFORE the fresh ciphertexts are written — so a now-shorter set
    /// leaves no orphaned higher-index slots, and a failure to write does not leave the person
    /// cleared-but-empty for longer than the single re-store call.
    ///
    /// **Fail loud, never silently key-less.** Throws `notBootstrapped` if the account's identity
    /// key isn't established (never a fresh key), and propagates
    /// `GroupKeyService.RecoveryError.contentKeyNotRecovered` when the person isn't found in the
    /// Click roster under any version the account holds (so a re-sync aborts BEFORE clearing,
    /// rather than wiping the roster and writing ciphertexts no wrap could open). The caller owns
    /// the §4.6 zeroing of the plaintext templates.
    func resyncOwnedPerson(
        personID: UUID,
        inClick clickID: UUID,
        templates: [Data],
        modelVersion: String,
        clearStaleSlots: () async throws -> Void
    ) async throws {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        // 1. Recover the person's EXISTING content key from the Click roster (the same value the
        //    vault wrap holds — "one embedding, many locks"). Never re-minted. MUST run while the
        //    embedding rows still exist, so it happens before the clear below.
        let contentKey = try await groupKeyService().recoverContentKey(
            personID: personID, fromClick: clickID, identity: identityKey)
        // 2. Re-seal the new template set under that same content key. The vault + group wraps are
        //    untouched and still open these ciphertexts.
        let ciphertexts = try vaultCrypto().resealTemplateSet(templates, under: contentKey)
        // 3. Now clear the stale embedding slots (reenroll_person) — after recovery, before the
        //    re-store — so a now-shorter set drops orphaned higher-index rows.
        try await clearStaleSlots()
        // 4. Write the fresh ciphertexts into the clean slots (store_embedding only).
        try await storagePort.restoreOwnedTemplateCiphertexts(
            personID: personID, templateCiphertexts: ciphertexts, modelVersion: modelVersion)
    }

    // MARK: - Guardian: recover an owned child's content key from a source Click (§6.3)

    /// Recover an owned child's CONTENT KEY by decrypting the source Click's group-wrap for that
    /// person — the recovery half of a CROSS-Click opt-in (PROTOCOL.md §6.3). The guardian already
    /// holds the source Click's group key as a member; this recovers the held version with the
    /// account's own bootstrapped identity key (the private half performs the ECDH on the Secure
    /// Enclave) and returns the child's content key, which the caller then re-wraps under a
    /// DIFFERENT (target) Click's group key via `GroupKeyService.optInPerson`.
    ///
    /// `fromFamilyClick` is the SOURCE Click the child is already opted into — for the running app
    /// this is the guardian's active family Click (its content key is wrapped under that Click's
    /// group key, written at enrolment). The content key is NEVER re-minted — "one embedding, many
    /// locks" (§3 / §6.3): the same content key already protecting the child's embedding is the one
    /// re-wrapped under the target Click, so a member of the target Click decrypts the SAME templates.
    ///
    /// **Fail loud, never silently key-less.** Throws `notBootstrapped` if the account's identity
    /// key isn't established (never a fresh key — a missed bootstrap reads as fail-closed, never as
    /// an unexpected key that could decrypt the wrong thing), and propagates
    /// `GroupKeyService.RecoveryError.contentKeyNotRecovered` when the child isn't found in the
    /// source roster under any version the guardian holds (so a cross-Click opt-in aborts rather
    /// than writing a degenerate wrap).
    func recoverOwnedContentKey(personID: UUID, fromFamilyClick familyClickID: UUID) async throws -> SymmetricKey {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        return try await groupKeyService().recoverContentKey(
            personID: personID, fromClick: familyClickID, identity: identityKey)
    }

    /// Add the `.group` wrap of an already-recovered content key under a TARGET Click's group-key
    /// version (PROTOCOL.md §6.3) — the wrap half of a cross-Click opt-in. Distinct from
    /// `optInOwnedPerson(personID:vaultWrappedContentKey:groupKeyVersion:)`: that one recovers the
    /// content key from the OWNER's vault wrap, whereas a cross-Click opt-in recovers it from the
    /// SOURCE Click's group wrap (`recoverOwnedContentKey`) — the content key is the same value
    /// either way ("one embedding, many locks"), but the recovery source differs. The embedding and
    /// content key are unchanged; only the outer wrap under the target Click's group key is added.
    func wrapRecoveredContentKey(
        personID: UUID,
        contentKey: SymmetricKey,
        intoGroupKeyVersion groupKeyVersion: GroupKeyVersionRef
    ) async throws {
        try await groupKeyService().optInPerson(
            personID: personID, contentKey: contentKey, groupKeyVersion: groupKeyVersion)
    }

    // MARK: - Admin: admit a new member → distribute the CURRENT group key (§6.2)

    /// Hand the Click's **current** group key to a freshly-admitted member (PROTOCOL.md §6.2) —
    /// the cryptographic half of an admin admitting a pending member. The admin holds the current
    /// group key as a member; this recovers the newest held version with the account's own
    /// bootstrapped identity key (the private half performs the ECDH on the Secure Enclave),
    /// then wraps that current key under the new member's identity public key and stores ONE
    /// extra wrap at the SAME version (`GroupKeyService.distributeCurrentKey`).
    ///
    /// **No rotation.** Admission is an ADD: it mints no new version and re-wraps no content key.
    /// Distributing the current key is sufficient and correct for a join (the new member gains
    /// access; nobody is being cut off), and it is far cheaper than a re-key. Rotation is reserved
    /// for leave/remove, where forward-only revocation is the point (§6.4 / §9).
    ///
    /// **Fail loud, never activate a keyless member.** Throws `notBootstrapped` if the admin's
    /// identity key isn't established, `NoCurrentGroupKeyError` if the admin holds no group key for
    /// the Click (it can't grant what it doesn't hold), and propagates the new member's
    /// missing/malformed-pubkey errors from `GroupKeyService`. The caller MUST treat any throw as
    /// "distribution failed" and NOT proceed to `admit_member`, so a member is never flipped to
    /// active without a group key to decrypt the roster with.
    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        // The admin recovers the version it currently holds (the live, newest one) and hands it to
        // the new member. No held key → the admin cannot distribute; fail loud (it must never
        // silently admit a member it can't actually key).
        let held = try await groupKeyService().fetchHeldGroupKeys(clickID: clickID, identity: identityKey)
        guard let current = held.values.max(by: { $0.version < $1.version }) else {
            throw NoCurrentGroupKeyError(clickID: clickID)
        }
        try await groupKeyService().distributeCurrentKey(
            toNewMember: newMemberID, currentVersion: current, inClick: clickID)
    }

    /// Raised when an admin tries to admit a member to a Click for which the admin holds no group
    /// key — there is nothing to distribute. Surfaced loudly so the admit orchestration aborts
    /// before flipping the membership active (no keyless member, §6.2).
    struct NoCurrentGroupKeyError: Error, Equatable { let clickID: UUID }

    enum CryptoCoreError: Error, Equatable {
        case notBootstrapped
    }
}
