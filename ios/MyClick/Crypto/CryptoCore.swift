import Foundation
import CryptoKit
import os

/// Loggers for `CryptoCore`'s best-effort paths (the durability escrow/recovery, ADR-0019 Option B),
/// following the `Logger(subsystem:category:)` convention used across the crypto layer.
private enum CryptoCoreLog {
    static let durability = Logger(subsystem: "camera.myclick", category: "CryptoCore.durability")
}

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

    /// True once `bootstrap()` has loaded or minted the account identity key.
    var isBootstrapped: Bool { identityKey != nil }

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

    // MARK: - Enrolment with an E2EE display name (names first)

    /// One person's enrolment payload, sealed under a SINGLE freshly-minted content key (§4.3,
    /// §6.3): the template ciphertexts + the vault wrap (as `enrolOwnedPerson` produces), PLUS
    /// the display name AND the age band sealed under the SAME content key (E2EE at rest — "the
    /// name [and the age band are] just another thing the content key locks", spec §3 / §6). Both
    /// field ciphertexts are produced at the same instant and under the same key as the templates,
    /// so the audience is guaranteed identical: exactly who can recognise the face can read the
    /// name and age band; the server, neither.
    struct SealedEnrolment {
        var templateCiphertexts: [Data]
        var wrappedContentKey: Data
        /// AES-256-GCM(displayName) under the person's content key — the value the writer sends
        /// to `create_person` as base64. Never a plaintext name leaves the device.
        var displayNameCiphertext: Data
        /// AES-256-GCM(ageBand label, e.g. "unknown"/"child") under the SAME person's content key
        /// (migration 0025). The value the writer sends to `create_person` as base64. Never a
        /// plaintext age band leaves the device. Sealed at the same instant, under the same key, as
        /// the name — same audience, same fail-loud discipline.
        var ageBandCiphertext: Data
        /// #813 — AES-256-GCM(first name) under the SAME person's content key (migration 0079), or `nil`
        /// when the caller supplied no structured name. Sealed at the same instant, under the same key, as
        /// the display name — so the audience is identical and no new key material is introduced.
        var firstNameCiphertext: Data?
        /// #813 — AES-256-GCM(surname) under the SAME person's content key (migration 0079), or `nil`.
        /// `nil` is legitimate, not a failure: the surname is OPTIONAL at family capture and required only
        /// where it is earned (a verification-required school Click — a later slice).
        var surnameCiphertext: Data?
    }

    /// Seal a freshly-enrolled owned person — templates AND display name — under ONE new content
    /// key, WITHOUT writing anything yet (spec §5.3 encrypt-on-write). The store is deferred to
    /// `storeSealedEnrolment` because the name ciphertext is needed at `create_person` time, and
    /// `create_person` must run before `store_embedding` (the embedding row FK-references the
    /// person). So the writer's order is: `sealEnrolment` → `create_person(nameCiphertext)` →
    /// `storeSealedEnrolment`. The content key is minted once here and reused for both the
    /// templates and the name; it is never re-minted, so the single vault wrap (and any later
    /// group wrap) opens both ("one embedding, many locks", §3 / §6.3).
    ///
    /// FAIL-LOUD on write (CLAUDE.md "no silent fallbacks"; spec §5.6): a crypto error throws and
    /// the enrolment write aborts — the writer NEVER falls back to sending a plaintext name or age.
    ///
    /// `ageBand` is the person's age-band label (e.g. "unknown"/"child"); it is sealed under the
    /// SAME content key, at the SAME instant, as the name and templates (migration 0025) — one
    /// content key locks all three, so the audience is identical. The default enrolment age band is
    /// "unknown" (the local model has no age field today), but the path is uniform: even "unknown"
    /// goes up as ciphertext, never a plaintext enum.
    ///
    /// #813 — `firstName` / `surname` (migration 0079) are the STRUCTURED name, sealed here through the
    /// SAME `sealField` helper, under the SAME content key, at the SAME instant as everything else. This is
    /// the family capture: the pair is born here and every Click the child later joins inherits it. Both
    /// are optional — `nil` (or blank) seals nothing and the corresponding ciphertext stays `nil`, which is
    /// exactly right for an optional surname and for a caller that has no structured name to give. No new
    /// key material, no new crypto: the surname is just one more thing the content key locks.
    func sealEnrolment(templates: [Data],
                       displayName: String,
                       ageBand: AgeBand,
                       firstName: String? = nil,
                       surname: String? = nil) throws -> SealedEnrolment {
        let vault = try vaultCrypto()
        let contentKey = vault.newPersonContentKey()
        let templateCiphertexts = try vault.resealTemplateSet(templates, under: contentKey)
        let nameCiphertext = try vault.sealField(Data(displayName.utf8), with: contentKey)
        let ageBandCiphertext = try vault.sealField(Data(ageBand.rawValue.utf8), with: contentKey)
        // #813 — seal the structured pair under the SAME content key. A nil/blank field seals nothing (the
        // ciphertext stays nil) rather than sealing an empty string, so "no surname" is represented as an
        // absent ciphertext server-side, not as an encrypted empty value the reader would have to special-case.
        let firstNameCiphertext = try Self.sealOptionalField(firstName, with: contentKey, vault: vault)
        let surnameCiphertext = try Self.sealOptionalField(surname, with: contentKey, vault: vault)
        let wrappedContentKey = try vault.wrapContentKeyUnderVault(contentKey)
        return SealedEnrolment(
            templateCiphertexts: templateCiphertexts,
            wrappedContentKey: wrappedContentKey,
            displayNameCiphertext: nameCiphertext,
            ageBandCiphertext: ageBandCiphertext,
            firstNameCiphertext: firstNameCiphertext,
            surnameCiphertext: surnameCiphertext)
    }

    /// #813 — seal one OPTIONAL structured-name field under an already-minted content key, reusing the same
    /// `sealField` primitive every other at-rest field uses (no bespoke crypto). Returns `nil` for a nil or
    /// whitespace-only value, so an absent surname stays absent rather than becoming an encrypted "".
    /// FAIL-LOUD: a genuine seal error throws, and the caller aborts before anything is sent — never a
    /// plaintext fallback (spec §5.6).
    private static func sealOptionalField(_ value: String?,
                                          with contentKey: SymmetricKey,
                                          vault: VaultCryptoService) throws -> Data? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return try vault.sealField(Data(trimmed.utf8), with: contentKey)
    }

    /// Store the template ciphertexts + vault wrap of an already-sealed enrolment (the second
    /// half of `sealEnrolment`, run AFTER `create_person`). Returns the vault-wrapped content key
    /// so the caller's opt-in re-wraps the SAME content key under the Click group key — never a
    /// re-minted one (§6.3). The name ciphertext was already carried into `create_person`, so it
    /// is not re-sent here; the server stores the name once, as ciphertext.
    @discardableResult
    func storeSealedEnrolment(
        personID: UUID, sealed: SealedEnrolment, modelVersion: String
    ) async throws -> Data {
        try await storagePort.storeOwnedTemplateSet(
            personID: personID,
            templateCiphertexts: sealed.templateCiphertexts,
            wrappedContentKey: sealed.wrappedContentKey,
            modelVersion: modelVersion)
        return sealed.wrappedContentKey
    }

    /// Re-seal an owned person's display name under their EXISTING content key, recovered from
    /// the Click roster — the rename / lazy-migration-backfill encrypt-on-write path (spec §5.3,
    /// §5.5). A rename happens long after enrolment, when no content key is in hand; this recovers
    /// it the same way `resyncBiometrics` does (the person is opted into `clickID`, so their
    /// content key is on the server wrapped under that Click's group key) and re-seals the name
    /// under it. The content key is NEVER re-minted — the same vault + group wraps still open the
    /// embedding and now the name ("one embedding, many locks").
    ///
    /// FAIL-LOUD (spec §5.6): throws `notBootstrapped` if the identity key isn't established, and
    /// propagates `GroupKeyService.RecoveryError.contentKeyNotRecovered` when the person isn't in
    /// the Click roster under any held version — so a rename that cannot be sealed aborts rather
    /// than sending a plaintext name. Returns the base64-ready name ciphertext.
    func sealDisplayName(_ name: String, forOwnedPerson personID: UUID, inClick clickID: UUID) async throws -> Data {
        let contentKey = try await recoverOwnedContentKeyVaultFirst(personID: personID, homeClick: clickID)
        return try vaultCrypto().sealField(Data(name.utf8), with: contentKey)
    }

    /// #813 — the STRUCTURED name (first name + surname) sealed under an owned person's EXISTING content
    /// key (migration 0079). The exact mirror of `sealDisplayName`, and the crypto behind the rename /
    /// edit / backfill path: a guardian filling or correcting a surname on the FAMILY record does it long
    /// after enrolment, when no content key is in hand, so the key is recovered the same way (the person is
    /// opted into `clickID`, so their content key is on the server wrapped under that Click's group key)
    /// and the pair is re-sealed under it. The content key is NEVER re-minted, so every Click that already
    /// inherits this person opens the new surname with the wrap it already holds — which is why a
    /// family-record edit propagates with nothing to re-distribute.
    ///
    /// Recovers the content key ONCE and seals both fields with it — two `sealDisplayName` calls would pay
    /// for the (network-touching) recovery twice and could, in principle, straddle a key rotation and seal
    /// the two halves of one name under different keys.
    ///
    /// Either field may be `nil`/blank: it seals nothing and returns a `nil` ciphertext, which the RPC's
    /// partial-update convention reads as "leave that field unchanged". FAIL-LOUD (spec §5.6): a recovery
    /// or seal error throws and the caller aborts — never a plaintext fallback.
    func sealStructuredName(firstName: String?,
                            surname: String?,
                            forOwnedPerson personID: UUID,
                            inClick clickID: UUID) async throws -> SealedStructuredName {
        let contentKey = try await recoverOwnedContentKeyVaultFirst(personID: personID, homeClick: clickID)
        let vault = try vaultCrypto()
        return SealedStructuredName(
            firstNameCiphertext: try Self.sealOptionalField(firstName, with: contentKey, vault: vault),
            surnameCiphertext: try Self.sealOptionalField(surname, with: contentKey, vault: vault))
    }

    /// #813 — the sealed structured pair returned by `sealStructuredName`. A `nil` ciphertext means "this
    /// field was not supplied", which the `update_person` RPC reads as "leave it unchanged" — NOT "clear it".
    struct SealedStructuredName: Equatable {
        var firstNameCiphertext: Data?
        var surnameCiphertext: Data?
    }

    /// Re-seal an owned person's AGE BAND under their EXISTING content key, recovered from the Click
    /// roster — the age-band edit / lazy-migration-backfill encrypt-on-write path (migration 0025),
    /// the exact mirror of `sealDisplayName`. An age-band change (or a legacy backfill) happens long
    /// after enrolment, when no content key is in hand; this recovers it the same way (the person is
    /// opted into `clickID`, so their content key is on the server wrapped under that Click's group
    /// key) and re-seals the age-band label under it. The content key is NEVER re-minted — the same
    /// vault + group wraps still open the embedding, the name, and now the age band ("one embedding,
    /// many locks"). Seals the enum's raw value (e.g. "child"); `update_person` receives base64
    /// ciphertext, never a plaintext enum.
    ///
    /// FAIL-LOUD (spec §5.6): throws `notBootstrapped` if the identity key isn't established, and
    /// propagates `GroupKeyService.RecoveryError.contentKeyNotRecovered` when the person isn't in the
    /// Click roster under any held version — so an age-band write that cannot be sealed aborts rather
    /// than sending a plaintext enum. Returns the base64-ready age-band ciphertext.
    func sealAgeBand(_ ageBand: AgeBand, forOwnedPerson personID: UUID, inClick clickID: UUID) async throws -> Data {
        let contentKey = try await recoverOwnedContentKeyVaultFirst(personID: personID, homeClick: clickID)
        return try vaultCrypto().sealField(Data(ageBand.rawValue.utf8), with: contentKey)
    }

    /// Recover an OWNED person's content key — VAULT-FIRST, with the home-Click group-key path as a
    /// fallback (the robust recovery the lazy-migration name/age-band backfill + rename use; spec §6.3
    /// "one embedding, many locks").
    ///
    /// **Why vault-first.** An owned person always has a `content_key_wrap` with
    /// `wrapped_under = 'vault_key'` (the owner's self-access wrap, written at enrolment, §4.1 step 7).
    /// The vault key is per-account, escrowed in iCloud Keychain (§3.1/§10), and is home-Click-
    /// INDEPENDENT — always available to the owner. Recovering the content key from THIS wrap (the same
    /// key + the same unwrap that opens the owner's own embeddings and age band) sidesteps a whole class
    /// of failure: when the account's home (family) Click is stale / duplicate / empty (issue #337 left a
    /// leftover duplicate family Click that holds NO `.group` wrap for the person), the old group-key-only
    /// recovery threw `contentKeyNotRecovered`, the re-seal threw, and the name was never sealed. The
    /// vault wrap ignores the duplicate Click entirely. It recovers the IDENTICAL content key — never
    /// re-minted — so the vault + every group wrap keep opening the name once it's sealed.
    ///
    /// **Fallback, not a replacement.** If the vault wrap is somehow absent (an old row that predates the
    /// vault wrap, or a foreign person `fetch_my_person_vault_wrap` returns nil for), fall back to the
    /// pre-existing home-Click group-key recovery — so this is strictly MORE robust than before and the
    /// normal single-account user (who also has the vault wrap) is unaffected.
    ///
    /// **Fail loud, never silently key-less.** Throws `notBootstrapped` if the identity/vault key isn't
    /// established (never a fresh key), and — when BOTH paths fail — propagates
    /// `GroupKeyService.RecoveryError.contentKeyNotRecovered`, so a re-seal that cannot find the content
    /// key aborts rather than sending a plaintext name/age band (spec §5.6). A vault-wrap read failure
    /// (transport) does NOT mask the group-key fallback: the read error is caught and the group path runs.
    private func recoverOwnedContentKeyVaultFirst(personID: UUID, homeClick clickID: UUID) async throws -> SymmetricKey {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        // 1. Vault wrap first — home-Click-independent. A present wrap that opens wins outright. A `nil`
        //    wrap (no vault wrap on the server) or a transport error falls through to the group path; a
        //    wrap that fails to OPEN (wrong/tampered) also falls through (fail-closed on the vault path).
        //    `try?` on the `Data?`-returning read flattens to `Data?`, so one binding unwraps both the
        //    thrown error and the "no wrap" case.
        if let vaultWrap = try? await storagePort.fetchMyPersonVaultWrap(personID: personID),
           let contentKey = try? vaultCrypto().unwrapContentKeyFromVault(vaultWrap) {
            return contentKey
        }
        // 2. Fallback: the pre-existing home-Click group-key recovery. Throws
        //    `contentKeyNotRecovered` if the person isn't in the home Click roster under any held
        //    version — which, combined with the vault path above failing, is the genuine "no key
        //    anywhere" case, surfaced loudly (never a plaintext fallback).
        return try await groupKeyService().recoverContentKey(
            personID: personID, fromClick: clickID, identity: identityKey)
    }

    /// The newest Click group-key version this account currently holds for `clickID`, or `nil`
    /// when it holds none (PROTOCOL.md §7.3). Recovers the held versions with the account's own
    /// bootstrapped identity key — the private half performs the ECDH on the Secure Enclave —
    /// and returns the highest-generation one (the live version a removed member cannot have).
    ///
    /// One row that failed identity-key unwrap during `unwrapHeldGroupKeyWrapRows` — version id + reason.
    struct GroupKeyWrapUnwrapFailure: Equatable {
        let groupKeyVersionID: UUID
        let reason: String
    }

    /// Unwrap server group-key wrap rows with this account's identity key — direct path for NSE cache
    /// warm. Bypasses `StoragePort` / hub snapshot caches; callers fetch wraps via `ApiClient` first.
    func unwrapHeldGroupKeyWrapRows(_ rows: [GroupKeyWrapRow]) throws -> (
        unwrapped: [GroupKeyVersionRef],
        failures: [GroupKeyWrapUnwrapFailure]
    ) {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        var unwrapped: [GroupKeyVersionRef] = []
        var failures: [GroupKeyWrapUnwrapFailure] = []
        for row in rows {
            guard let wrapped = Data(base64Encoded: row.wrappedGroupKeyBase64, options: .ignoreUnknownCharacters),
                  !wrapped.isEmpty else {
                failures.append(GroupKeyWrapUnwrapFailure(
                    groupKeyVersionID: row.groupKeyVersionID,
                    reason: "bad base64 wrap len=\(row.wrappedGroupKeyBase64.count)"))
                continue
            }
            do {
                let key = try KeyWrap.unwrap(wrapped, with: identityKey)
                unwrapped.append(GroupKeyVersionRef(
                    versionID: row.groupKeyVersionID,
                    key: GroupKey(key),
                    version: row.version))
            } catch {
                failures.append(GroupKeyWrapUnwrapFailure(
                    groupKeyVersionID: row.groupKeyVersionID,
                    reason: "unwrap failed wrapBytes=\(wrapped.count) error=\(error)"))
            }
        }
        return (unwrapped.sorted { $0.version < $1.version }, failures)
    }

    /// This is the held-group-key fetch the guardian opt-in needs: the active Click's group-key
    /// version under which a freshly-enrolled owned person's content key is re-wrapped, so the
    /// person enters the Click's recognition roster. `bootstrap()` must have run first (the
    /// account's identity key is required); throws `notBootstrapped` otherwise — fail loud.
    func heldGroupKeyVersion(forClick clickID: UUID) async throws -> GroupKeyVersionRef? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        let held = try await groupKeyService().fetchHeldGroupKeys(clickID: clickID, identity: identityKey)
        // Prefer the newest generation the member holds (the live one; §7.3 / §9.1).
        guard let newest = held.values.max(by: { $0.version < $1.version }) else { return nil }
        NotifKeyCacheRefresher.cacheHeldVersions(Array(held.values), clickID: clickID)
        return newest
    }

    /// Every group-key version this account currently holds for `clickID`, oldest first. The NSE cache
    /// stores one wrapped entry per version so a poke naming any held generation can decrypt.
    func allHeldGroupKeyVersions(forClick clickID: UUID) async throws -> [GroupKeyVersionRef] {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        let held = try await groupKeyService().fetchHeldGroupKeys(clickID: clickID, identity: identityKey)
        let versions = held.values.sorted { $0.version < $1.version }
        NotifKeyCacheRefresher.cacheHeldVersions(versions, clickID: clickID)
        return versions
    }

    /// The SPECIFIC group-key version this account holds for `clickID`, by version id — or `nil` when it
    /// holds none for that version (PROTOCOL.md §7.3 / §11.3). Unlike `heldGroupKeyVersion` (which returns
    /// the MAX version), this selects the exact generation a blob names. The Streaming receive path needs
    /// it: a streamed blob's per-blob key is wrapped under the group-key version that was current at PUBLISH
    /// time (carried back as the deliver response's `group_key_version_id`), and after a rotation the
    /// current MAX version is a DIFFERENT key — so unwrapping the blob key requires selecting by the blob's
    /// version, not the newest one. Recovers the held versions with the account's own bootstrapped identity
    /// key (its private half performs the ECDH on the Secure Enclave).
    ///
    /// FAIL-CLOSED: a non-member, or a member who does not hold THIS version (e.g. a member admitted after
    /// the blob was published, who only holds later versions, or one whose wrap won't open) gets `nil` — the
    /// receive path then surfaces an explicit "can't decrypt" state, never a blank-but-fine tile. Throws
    /// `notBootstrapped` if the identity key isn't established (never a fresh key).
    func heldGroupKey(forClick clickID: UUID, versionID: UUID) async throws -> SymmetricKey? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        let held = try await groupKeyService().fetchHeldGroupKeys(clickID: clickID, identity: identityKey)
        NotifKeyCacheRefresher.cacheHeldVersions(Array(held.values), clickID: clickID)
        return held[versionID]?.key.symmetricKey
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
    ///
    /// FAIL-LOUD (#457): the returned `DecryptedRoster` carries `undecryptablePersonIDs` alongside
    /// the recognition `roster` — persons this account HELD the group key for but whose templates
    /// still would not open (orphaned/corrupt enrolment, distinct from the legitimate "version not
    /// held" case). Purely additive: recognition reads `.roster` exactly as before.
    func decryptRoster(clickID: UUID) async throws -> DecryptedRoster {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        return try await groupKeyService().decryptRoster(clickID: clickID, identity: identityKey)
    }

    /// Open an owned person's display-name ciphertext — the decrypt-on-read path for the owner's
    /// people list (spec §5.3). Recovers the person's content key from the Click roster (the
    /// available recovery seam, identical key to the vault wrap — "one embedding, many locks") and
    /// opens the name under it. Returns `nil` (FAIL-CLOSED, spec §5.6) when the name cannot be
    /// decrypted — the caller does not hold the content key, or the ciphertext is
    /// tampered/truncated (AES-GCM is authenticated, so it throws rather than yielding junk). The
    /// caller shows no name for that row; there is no plaintext fallback. A `nil` ciphertext (an
    /// unconverted legacy row) is also `nil` here and the caller falls back to its LOCAL roster
    /// name (not a server plaintext — none is ever returned over the wire).
    ///
    /// Throws only `notBootstrapped` (the identity key isn't established — fail loud, never a
    /// fresh key). An undecryptable name is a returned `nil`, not a throw, so a single bad row
    /// never blanks the whole list.
    func openOwnedDisplayName(_ ciphertext: Data?, forOwnedPerson personID: UUID, inClick clickID: UUID) async throws -> String? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        guard let ciphertext, !ciphertext.isEmpty else { return nil }   // unconverted legacy row → caller uses local name
        // Recover the content key from the Click roster; if the person isn't recoverable, fail closed.
        guard let contentKey = try? await groupKeyService().recoverContentKey(
            personID: personID, fromClick: clickID, identity: identityKey) else {
            return nil
        }
        // AES-GCM is authenticated: a wrong key / tampered ciphertext throws → fail-closed (nil).
        guard let plaintext = try? vaultCrypto().openField(ciphertext, with: contentKey),
              let name = String(data: plaintext, encoding: .utf8) else {
            return nil
        }
        return name
    }

    /// Open an owned person's age-band ciphertext — the decrypt-on-read path for the owner's people
    /// list (migration 0025), the exact mirror of `openOwnedDisplayName`. Recovers the person's
    /// content key from the Click roster (identical key to the vault wrap — "one embedding, many
    /// locks") and opens the age band under it, mapping the decrypted label back to an `AgeBand`.
    /// Returns `nil` (FAIL-CLOSED, spec §5.6) when the age band cannot be decrypted — the caller does
    /// not hold the content key, the ciphertext is tampered/truncated (AES-GCM is authenticated, so
    /// it throws rather than yielding junk), or the plaintext is not a known age-band label. A `nil`
    /// ciphertext (an unconverted legacy row) is also `nil` here and the caller falls back to the
    /// legacy plaintext enum the owner-scoped read returns for that row (never a server plaintext for
    /// a non-entitled caller — the read is guardianship-gated, so the legacy enum is the owner's own
    /// datum, to be re-sealed).
    ///
    /// Throws only `notBootstrapped` (the identity key isn't established — fail loud, never a fresh
    /// key). An undecryptable age band is a returned `nil`, not a throw, so a single bad row never
    /// blanks the whole list.
    func openOwnedAgeBand(_ ciphertext: Data?, forOwnedPerson personID: UUID, inClick clickID: UUID) async throws -> AgeBand? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        guard let ciphertext, !ciphertext.isEmpty else { return nil }   // unconverted legacy row → caller uses the legacy enum
        // Recover the content key from the Click roster; if the person isn't recoverable, fail closed.
        guard let contentKey = try? await groupKeyService().recoverContentKey(
            personID: personID, fromClick: clickID, identity: identityKey) else {
            return nil
        }
        // AES-GCM is authenticated: a wrong key / tampered ciphertext throws → fail-closed (nil).
        guard let plaintext = try? vaultCrypto().openField(ciphertext, with: contentKey),
              let label = String(data: plaintext, encoding: .utf8),
              let ageBand = AgeBand(rawValue: label) else {
            return nil
        }
        return ageBand
    }

    // MARK: - Admin: decrypt a PENDING child's name for the approval queue (follow-on sweep)

    /// Open the display name of a PENDING-opt-in child in the admin's approval queue — the decrypt-on-
    /// read path for `get_pending_approvals` (migration 0022). The pending child is NOT yet in the
    /// roster, so `decryptRoster`/`recoverContentKey` (which read only APPROVED opt-ins) cannot reach
    /// them; instead the queue read returns the child's `.group` content-key wrap (`wrappedContentKey`)
    /// + its `groupKeyVersionID` directly. The admin is a Click MEMBER, so holds that group key: this
    /// recovers the held key for the named version, unwraps the content key with it, and opens the name
    /// under that content key — exactly the audience entitled to recognise the child (every Click
    /// member) can read the pending name; the server, neither.
    ///
    /// Returns `nil` (FAIL-CLOSED, spec §5.6) when the name cannot be decrypted: the admin holds no key
    /// for that version, the wrap won't open, the ciphertext is tampered (AES-GCM is authenticated), or
    /// the queue row had no wrap (a malformed partial opt-in). The approval row then shows no name
    /// rather than a wrong/placeholder one. A `nil` name ciphertext (an unconverted legacy person) is
    /// also `nil` here. Throws only `notBootstrapped` (the identity key isn't established — fail loud).
    func openPendingApprovalName(
        nameCiphertext: Data?,
        wrappedContentKey: Data?,
        groupKeyVersionID: UUID?,
        inClick clickID: UUID
    ) async throws -> String? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        guard let nameCiphertext, !nameCiphertext.isEmpty,
              let wrappedContentKey, !wrappedContentKey.isEmpty,
              let groupKeyVersionID else {
            return nil   // no ciphertext or no `.group` wrap → fail-closed (no name shown)
        }
        // Recover the held group keys for this Click; pick the version the wrap names. A non-member /
        // missing version → fail-closed (nil).
        guard let held = try? await groupKeyService().fetchHeldGroupKeys(clickID: clickID, identity: identityKey),
              let versionRef = held[groupKeyVersionID] else {
            return nil
        }
        // Unwrap the content key with that group key, then open the name under it. AES-GCM is
        // authenticated, so a wrong key / tampered ciphertext throws → fail-closed (nil).
        guard let contentKey = try? BlobCrypto.unwrap(wrappedContentKey, under: versionRef.key.symmetricKey),
              let plaintext = try? vaultCrypto().openField(nameCiphertext, with: contentKey),
              let name = String(data: plaintext, encoding: .utf8) else {
            return nil
        }
        return name
    }

    /// Open the display name of an APPROVED recognised person in a Click's roster — the decrypt-on-read
    /// path for the "Recognised people" member-facing list (Clicks UX wave-2 #6, migration 0028). A
    /// recognised person is anyone opted INTO the Click (often, but not always, a child); the list read
    /// returns, per person, their `display_name_ciphertext` PLUS the `.group` content-key wrap
    /// (`wrappedContentKey`) + its `groupKeyVersionID`. The viewer is a Click MEMBER, so holds that
    /// group key: this is the EXACT same recovery as the pending-approval queue — recover the held key
    /// for the named version, unwrap the content key, open the name under it — so it delegates to
    /// `openPendingApprovalName`. Exactly the audience entitled to recognise the person (every member)
    /// can read the name; the server, neither.
    ///
    /// Returns `nil` (FAIL-CLOSED, spec §5.6 / CLAUDE.md decrypt discipline) whenever the name can't be
    /// decrypted: the viewer holds no key for that version, the wrap won't open, the ciphertext is
    /// tampered (AES-GCM is authenticated), or there's no ciphertext/wrap (an unconverted legacy person).
    /// The row then shows a neutral placeholder rather than a wrong/leaked name. Throws only
    /// `notBootstrapped` (the identity key isn't established — fail loud).
    func openRecognisedPersonName(
        nameCiphertext: Data?,
        wrappedContentKey: Data?,
        groupKeyVersionID: UUID?,
        inClick clickID: UUID
    ) async throws -> String? {
        try await openPendingApprovalName(
            nameCiphertext: nameCiphertext,
            wrappedContentKey: wrappedContentKey,
            groupKeyVersionID: groupKeyVersionID,
            inClick: clickID)
    }

    // MARK: - Click name under the group key (E2EE at rest — follow-on sweep)

    /// Seal a Click's name under a group key already in hand — the create-flow encrypt-on-write path
    /// (spec §3 / §6). When a Click is created, the group key is minted in the SAME flow (the creator
    /// distributes group-key v1 to self), so the name is sealed under that key at the same instant,
    /// before `create_click` is called. The audience is guaranteed identical: exactly who holds the
    /// group key (every Click member) can read the name; the server, neither. No bootstrap needed —
    /// the key is supplied; this is a pure seal. FAIL-LOUD on write: a crypto error throws and the
    /// create aborts (the writer NEVER falls back to a plaintext Click name).
    func sealClickName(_ name: String, underGroupKey groupKey: GroupKey) throws -> Data {
        try groupKeyService().sealField(Data(name.utf8), underGroupKey: groupKey)
    }

    /// Re-seal a Click's name under its EXISTING group key, recovered from the held wraps — the
    /// rename / lazy-migration-backfill encrypt-on-write path (spec §5.3, §5.5). A rename happens long
    /// after creation, when no group key is in hand; this recovers the newest held version (the same
    /// fetch the roster read uses) and re-seals the name under it. Only a member who holds the group
    /// key can rename, which matches the `update_click` `is_admin` gate (an admin is a member).
    ///
    /// FAIL-LOUD (spec §5.6): throws `notBootstrapped` if the identity key isn't established, and
    /// `NoCurrentGroupKeyError` when the account holds no group key for the Click (it can't seal under
    /// a key it doesn't hold) — so a rename that cannot be sealed aborts rather than sending a
    /// plaintext name. Returns the base64-ready name ciphertext.
    func sealClickName(_ name: String, forClick clickID: UUID) async throws -> Data {
        guard let groupKey = try await heldGroupKeyVersion(forClick: clickID)?.key else {
            throw NoCurrentGroupKeyError(clickID: clickID)
        }
        return try groupKeyService().sealField(Data(name.utf8), underGroupKey: groupKey)
    }

    /// Open a Click's name ciphertext under the held group key — the decrypt-on-read path for every
    /// surface that shows a Click name (browse list, detail, exposure pills, the recognition chip;
    /// spec §3 / §6). Recovers the newest group-key version the account holds for the Click and opens
    /// the name under it. Returns `nil` (FAIL-CLOSED, spec §5.6) when the name cannot be decrypted —
    /// the account is not a member (holds no group key), or the ciphertext is tampered/truncated
    /// (AES-GCM is authenticated, so it throws rather than yielding junk). The caller shows no name
    /// for that Click; there is no plaintext fallback that could leak a name to a non-member. A `nil`
    /// ciphertext (an unconverted legacy Click) is also `nil` here and the caller falls back to its
    /// own cached/last-good name (never a server plaintext — none is ever returned to a non-member).
    ///
    /// Throws only `notBootstrapped` (the identity key isn't established — fail loud, never a fresh
    /// key). An undecryptable name is a returned `nil`, not a throw, so one bad Click never blanks a list.
    func openClickName(_ ciphertext: Data?, forClick clickID: UUID) async throws -> String? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        _ = identityKey   // bootstrap gate; heldGroupKeyVersion performs the ECDH with the held key
        guard let ciphertext, !ciphertext.isEmpty else { return nil }   // unconverted legacy Click → caller uses cached name
        // Recover the newest held group-key version; a non-member holds none → fail-closed (nil).
        // `try?` flattens the throw to nil; the function's own optional gives "held a version?".
        guard let versionRef = (try? await heldGroupKeyVersion(forClick: clickID)) ?? nil else { return nil }
        let groupKey = versionRef.key
        // AES-GCM is authenticated: a wrong key / tampered ciphertext throws → fail-closed (nil).
        guard let plaintext = try? groupKeyService().openField(ciphertext, underGroupKey: groupKey),
              let name = String(data: plaintext, encoding: .utf8) else {
            return nil
        }
        return name
    }

    // MARK: - Server-blind ACCOUNT DISPLAY NAME — four audiences, four keys (migration 0027)

    /// Seal the account's OWN display name under the VAULT key — the SELF-view path (design §3.1).
    /// The vault key is per-account and escrowed in iCloud Keychain (§3.1/§10), so the name decrypts
    /// on every device the account signs into, and no other account — nor the server — can read it.
    /// No content-key indirection: a self-only datum has one audience (self), and the vault key is
    /// self's private key, so the name seals under it directly. FAIL-LOUD on write: a crypto error
    /// throws and the write aborts (never a plaintext name to `set_my_display_name`). Returns the
    /// base64-ready ciphertext.
    func sealOwnDisplayName(_ name: String) throws -> Data {
        try vaultCrypto().sealUnderVault(Data(name.utf8))
    }

    /// Open the account's own display-name ciphertext under the vault key — the decrypt-on-read path
    /// for the self-view (design §3.1). Returns `nil` (FAIL-CLOSED) when the name is unset (a `nil`/
    /// empty ciphertext) or cannot be decrypted (a tampered ciphertext — AES-GCM is authenticated, so
    /// it throws rather than yielding junk). The caller shows a neutral placeholder; there is no
    /// plaintext fallback. Throws only `notBootstrapped` (the vault key isn't established — fail loud).
    func openOwnDisplayName(_ ciphertext: Data?) throws -> String? {
        let vault = try vaultCrypto()   // throws notBootstrapped if the vault key isn't established
        guard let ciphertext, !ciphertext.isEmpty else { return nil }   // unset → no name
        guard let plaintext = try? vault.openUnderVault(ciphertext),
              let name = String(data: plaintext, encoding: .utf8) else {
            return nil   // tampered / wrong key → fail-closed
        }
        return name
    }

    /// Seal a member's OWN display name under a Click's GROUP KEY already in hand — the CO-MEMBER-view
    /// path when the group key is held in the same flow (design §3.2). Used by the create-Click path:
    /// the creator mints + distributes group-key v1 to self, then seals their member name under that
    /// SAME key at the same instant, so every co-member can read it. No bootstrap needed — the key is
    /// supplied; this is a pure seal that delegates to the Click-name group-key field seal (same
    /// AEAD, same key audience). FAIL-LOUD on write.
    func sealMemberName(_ name: String, underGroupKey groupKey: GroupKey) throws -> Data {
        try sealClickName(name, underGroupKey: groupKey)
    }

    /// Seal a member's OWN display name under the Click's EXISTING group key, recovered from the held
    /// wraps — the CO-MEMBER-view path long after the key was distributed (design §3.2): the "Your
    /// name" edit re-seals the member's name for each Click they belong to. Delegates to the Click-
    /// name group-key field seal (recovers the newest held version and seals under it). FAIL-LOUD
    /// (spec §5.6): throws `notBootstrapped` if the identity key isn't established and
    /// `NoCurrentGroupKeyError` when the account holds no group key for the Click — so a member-name
    /// write that cannot be sealed aborts rather than sending a plaintext name. Returns the base64-
    /// ready ciphertext.
    func sealMemberName(_ name: String, forClick clickID: UUID) async throws -> Data {
        try await sealClickName(name, forClick: clickID)
    }

    /// Open a member's display-name ciphertext under the held group key — the decrypt-on-read path for
    /// the member-list surface (design §3.2). Delegates to `openClickName` (recovers the newest held
    /// group-key version and opens under it): exactly the same key and audience. Returns `nil`
    /// (FAIL-CLOSED) when the name is unset or cannot be decrypted (non-member / tampered ciphertext);
    /// the caller shows a neutral placeholder, never a plaintext fallback. Throws only
    /// `notBootstrapped`.
    func openMemberName(_ ciphertext: Data?, forClick clickID: UUID) async throws -> String? {
        try await openClickName(ciphertext, forClick: clickID)
    }

    /// Seal the INVITER's own display name under a Click's GROUP KEY already in hand — the
    /// INVITER-name-view path at `create_invite` (design §3.4). The inviter holds the group key as a
    /// member; the invite link carries the group key (ADR-0011), so the invitee decrypts who invited
    /// them. Delegates to the Click-name group-key field seal — same key, same audience as a member
    /// name. FAIL-LOUD on write. Returns the base64-ready ciphertext.
    func sealInviterName(_ name: String, underGroupKey groupKey: GroupKey) throws -> Data {
        try sealClickName(name, underGroupKey: groupKey)
    }

    /// Seal the INVITER's own display name under the Click's EXISTING group key, recovered from the
    /// held wraps — the INVITER-name-view path when no key is in hand at invite time (design §3.4).
    /// Delegates to `sealClickName(_:forClick:)`. FAIL-LOUD: throws `notBootstrapped` /
    /// `NoCurrentGroupKeyError`. Returns the base64-ready ciphertext.
    func sealInviterName(_ name: String, forClick clickID: UUID) async throws -> Data {
        try await sealClickName(name, forClick: clickID)
    }

    /// Open the INVITER's name ciphertext under the held group key — the decrypt-on-read path for the
    /// invite preview (design §3.4). The previewer holds the group key from the invite link
    /// (ADR-0011), so this delegates to `openClickName`. Returns `nil` (FAIL-CLOSED) when the name is
    /// unset or cannot be decrypted; the preview shows a neutral placeholder. Throws only
    /// `notBootstrapped`.
    func openInviterName(_ ciphertext: Data?, forClick clickID: UUID) async throws -> String? {
        try await openClickName(ciphertext, forClick: clickID)
    }

    /// Seal a joiner's OWN display name under the INVITER'S IDENTITY PUBLIC KEY (ECIES over P-256) —
    /// the PENDING-member-view path at join (design §3.3). At join the group key is NOT yet shared
    /// (admission distributes it, §6.2), so the joiner cannot seal under it; instead they seal to the
    /// inviter's identity public key (carried in the invite, ADR-0011), so ONLY the inviter/admin's
    /// Secure Enclave can read the pending name before admitting them. No bootstrap needed — the
    /// recipient's PUBLIC key is supplied; this is a pure seal via `KeyWrap.sealToPublicKey` (the same
    /// ECIES primitive that delivers group keys, §3.3). FAIL-LOUD on write: a malformed pubkey or a
    /// crypto error throws and the write aborts (never a plaintext name to `set_pending_name`).
    /// Returns the base64-ready ciphertext.
    func sealNameForInviter(_ name: String, inviterIdentityPubkey: Data) throws -> Data {
        let recipient: P256.KeyAgreement.PublicKey
        do {
            recipient = try P256.KeyAgreement.PublicKey(x963Representation: inviterIdentityPubkey)
        } catch {
            throw SealError.malformedInviterPublicKey
        }
        return try KeyWrap.sealToPublicKey(Data(name.utf8), under: recipient)
    }

    /// Open a PENDING member's name ciphertext with the account's OWN Enclave identity private key —
    /// the decrypt-on-read path for the admit queue (design §3.3). The admitting admin is the inviter
    /// (beta assumption — see the migration / data-model §9.6), so they hold the matching identity
    /// private key; the Enclave performs the ECDH. Returns `nil` (FAIL-CLOSED) when the name is unset
    /// or cannot be decrypted — a DIFFERENT admin (a different identity key, the multi-admin gap), a
    /// tampered ciphertext (AES-GCM is authenticated), or a `nil` ciphertext. The admit row then shows
    /// a neutral placeholder for that member, never a wrong/leaked name. Throws only `notBootstrapped`
    /// (the identity key isn't established — fail loud, never a fresh key).
    func openPendingMemberName(_ ciphertext: Data?) throws -> String? {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        guard let ciphertext, !ciphertext.isEmpty else { return nil }   // unset → no name
        guard let plaintext = try? KeyWrap.openFromIdentity(ciphertext, with: identityKey),
              let name = String(data: plaintext, encoding: .utf8) else {
            return nil   // wrong identity key (different admin) / tampered → fail-closed
        }
        return name
    }

    /// Raised when a pending-member name is sealed against a malformed inviter identity public key —
    /// the wrap target cannot be parsed (design §3.3). Surfaced loudly so the join flow's name write
    /// aborts rather than sending a plaintext name or a degenerate ciphertext.
    enum SealError: Error, Equatable {
        case malformedInviterPublicKey
    }

    /// The Slice-4 group-key ratchet, bound to the same Storage Port (§6).
    func groupKeyService() -> GroupKeyService {
        GroupKeyService(storagePort: storagePort)
    }

    /// The ADR-0019 Option B group-key durability service, bound to the same Storage Port and the
    /// established vault key (the vault key is required, so `bootstrap()` must have run first — fail
    /// loud with `notBootstrapped`, never a fresh key).
    func groupKeyDurabilityService() throws -> GroupKeyDurabilityService {
        GroupKeyDurabilityService(storagePort: storagePort, vaultCrypto: try vaultCrypto())
    }

    /// Best-effort escrow of a Click group-key version under the account's vault key (ADR-0019 Option
    /// B). Never throws into the caller — the durability write must not block click-create / admit /
    /// rotation (a crypto setup error before the seal is the only thing that could throw here, and it
    /// is logged + swallowed). Call after a key is established/minted, with the version id the server
    /// assigned. `bootstrap()` must have run (the vault key is required); if it has not, the failure is
    /// logged inside the service rather than propagated.
    ///
    /// **VALIDATE-BEFORE-ESCROW (issue #503 A2).** A divergent key must never ENTER the escrow — once
    /// escrowed, the #502 recovery guard is the only thing that stops it being re-installed, and a second
    /// device that fetches the escrow could re-propagate it. So before the seal, prove the key opens this
    /// version's roster content (authenticated AES-GCM); a divergent key is logged loud and the escrow is
    /// SKIPPED. The carve-out is unchanged: a version with no opted-in content to witness (a childless
    /// Click) escrows as before. The caller may pass `validatedRosterRows` it already read (admit does), to
    /// avoid a second roster fetch; otherwise this reads the roster itself. A roster-read failure does NOT
    /// block the escrow (best-effort: we fall back to escrowing, since the #502 recovery guard still
    /// protects the install side) — it is only an OPPORTUNISTIC pre-filter here.
    func backUpGroupKey(
        _ groupKey: GroupKey, versionID: UUID, clickID: UUID, validatedRosterRows: [RosterCiphertextEntry]? = nil
    ) async {
        guard let durability = try? groupKeyDurabilityService() else {
            CryptoCoreLog.durability.error(
                "Group-key vault escrow skipped for Click \(clickID, privacy: .public): vault key not bootstrapped — key not yet durable across identity-key loss.")
            return
        }
        // Validate-before-escrow (#503 A2). Use the rows the caller already read, else read them now.
        let rosterRows: [RosterCiphertextEntry]?
        if let validatedRosterRows {
            rosterRows = validatedRosterRows
        } else {
            rosterRows = try? await storagePort.fetchRosterCiphertext(clickID: clickID)
        }
        if let rosterRows,
           !GroupKeyContentValidator.keyOpensContent(
               groupKey.symmetricKey, forVersionID: versionID, against: rosterRows, clickID: clickID) {
            CryptoCoreLog.durability.error(
                "Group-key vault escrow REFUSED for Click \(clickID, privacy: .public) version-id \(versionID, privacy: .public): the key does NOT decrypt this version's content — a DIVERGENT key (issue #503 A2). Not escrowing a key that opens nothing; re-key the Click to heal.")
            return
        }
        await durability.backUpGroupKey(groupKey, versionID: versionID, clickID: clickID)
    }

    /// Recover + re-wrap every escrowed group-key version for a Click under the account's FRESH
    /// identity key (ADR-0019 Option B) — the durability payoff on identity-key loss. Idempotent;
    /// run at provisioning for a Click the device holds NO current group key for. Best-effort: returns
    /// the count recovered (0 when there is nothing escrowed or every re-wrap was rejected — e.g. a
    /// non-admin Click); never throws. `bootstrap()` must have run (identity + vault keys required);
    /// if not, the attempt is logged + skipped.
    @discardableResult
    func recoverGroupKeysFromVault(forClick clickID: UUID, accountID: UUID) async -> Int {
        guard let identityKey, let durability = try? groupKeyDurabilityService() else {
            CryptoCoreLog.durability.error(
                "Group-key vault recovery skipped for Click \(clickID, privacy: .public): identity/vault key not bootstrapped.")
            return 0
        }
        return await durability.recoverAndReWrap(
            clickID: clickID, accountID: accountID, identityPublicKey: identityKey.publicKey)
    }

    // MARK: - Guardian: opt an owned person into a Click (§6.3)

    /// Compute the `.group` content-key wrap BYTES of an owned person's content key, under a Click
    /// group-key version — WITHOUT storing anything (§6.3). The owner already holds the person's
    /// content key wrapped under their vault key (written at enrolment); this recovers it with the
    /// vault key and re-wraps it under the group key, returning the wrap bytes. The embedding and
    /// content key are unchanged — this is purely the outer wrap ("one embedding, many locks").
    ///
    /// This is the seam the ATOMIC enrolment write uses: the group wrap must be computed IN MEMORY,
    /// before any network write, so it can be handed to the single `enrol_person` RPC alongside the
    /// vault wrap + the sealed templates (so a missing/un-held group key, or any crypto failure,
    /// leaves NOTHING written). `optInOwnedPerson` below is the store-it-now path for the granular
    /// (cross-Click) opt-in, factored on top of this so the wrap computation lives in one place.
    ///
    /// FAIL-LOUD: a vault-wrap that won't open (wrong/tampered key) throws here, so the enrol aborts
    /// before sending anything — never a degenerate wrap on the server.
    func groupWrapContentKey(
        vaultWrappedContentKey: Data,
        groupKeyVersion: GroupKeyVersionRef
    ) throws -> Data {
        // Recover the person's content key with the vault key (never re-minted, §6.3) and wrap it
        // under the group key — the same AES-256-GCM wrap GroupKeyService.optInPerson performs.
        let contentKey = try vaultCrypto().unwrapContentKeyFromVault(vaultWrappedContentKey)
        return try BlobCrypto.wrap(contentKey, under: groupKeyVersion.key.symmetricKey)
    }

    /// Opt an owned person into a Click: add the `.group` wrap of this person's existing
    /// content key, under the Click's group key (§6.3). The owner already holds the person's
    /// content key wrapped under their vault key (written at enrolment); this recovers it with
    /// the vault key and re-wraps it under the group key — the embedding and content key are
    /// unchanged, only the outer wrap is added (§6.3 "one embedding, many locks").
    ///
    /// `vaultWrappedContentKey` is the person's vault-wrapped content key (the owner-private
    /// wrap the owner can fetch back for their own person); `groupKeyVersion` names the Click
    /// group-key version and its key (the guardian obtained the key as a member of the Click).
    ///
    /// This is the STORE-NOW path for the granular (cross-Click) opt-in — distinct from
    /// `groupWrapContentKey` above, which only computes the wrap bytes for the atomic enrol RPC.
    /// Both share the same wrap computation (`BlobCrypto.wrap` under the group key); this one also
    /// stores the wrap immediately via the Storage Port.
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

    // MARK: - Re-import / re-enrol of an ALREADY-enrolled person — REUSE the content key (#496/#507, ADR-0020)

    /// Whether `personID` already has a server record this account OWNS — the SERVER-TRUTH existence check
    /// the enrolment / import write site uses to decide MINT-vs-REUSE (issue #496/#507, ADR-0020).
    ///
    /// The signal is the owner's `vault_key` content-key wrap (`fetch_my_person_vault_wrap`, migration 0029):
    /// it is written at the FIRST enrolment, is is_guardian-gated (so it only ever returns the caller's own
    /// person), and is home-Click-INDEPENDENT — always available to the owner regardless of which Click the
    /// person is opted into. A non-`nil` wrap is the durable, cross-launch, cross-reinstall proof that this
    /// person was already enrolled and ALREADY HAS A CONTENT KEY. The in-process `writtenPersonIDs` guard the
    /// writer keeps is empty after a relaunch, so it cannot answer this — only the server can, which is why a
    /// re-import after relaunch must consult THIS, not the in-process set (the #496/#507 root cause).
    ///
    /// **Broadened existence, never a false "new" (F3, #496/#507).** A person with embeddings + a group wrap
    /// but NO vault wrap (an unenforced-invariant edge: a legacy/partial row) would, on a vault-wrap-only
    /// check, read as "new" → MINT → re-strand peer wraps. So existence is "vault wrap present OR the person
    /// has any readable embedding (an embedding row implies a group content-key wrap — the roster join needs
    /// both)". Either signal routes to the REUSE path, whose recovery already falls back vault-first → group.
    ///
    /// **Fail loud, never a false "new".** Throws `notBootstrapped` if the vault key isn't established (a
    /// missed bootstrap must never read as "new person → mint a fresh content key", which is exactly the
    /// divergence we are eliminating). The vault-wrap read PROPAGATES its transport error — an un-answerable
    /// existence check is a hard failure, NOT a silent mint over an existing content key. The embedding-witness
    /// fallback only ever turns a "no vault wrap" into a MORE-likely "exists" (it can add a true, never flip a
    /// false), so its own best-effort reads cannot manufacture a false "new".
    func personHasServerRecord(personID: UUID, homeClick homeClickID: UUID? = nil) async throws -> Bool {
        _ = try vaultCrypto()   // bootstrap gate (fail loud, never a fresh key) — the read itself is opaque
        if try await storagePort.fetchMyPersonVaultWrap(personID: personID) != nil {
            return true
        }
        // No vault wrap — broaden (F3): a readable embedding anywhere the owner holds the key means the person
        // already exists (with a group wrap), so REUSE, never mint. Enumerate the person's Clicks from the
        // server (the exposure read EXCLUDES the family Click, so add the supplied home Click explicitly) and
        // check each readable roster for an embedding row of theirs. Best-effort: a read failure here can only
        // FAIL to find an existing embedding (leaving the vault-wrap=nil "no" standing); it can never
        // manufacture a false "new", and a genuinely-new person (no vault wrap, no embedding) is "no".
        var clickIDs = Set((try? await storagePort.listMyPeopleClickExposure(personID: personID))?.map(\.clickID) ?? [])
        if let homeClickID { clickIDs.insert(homeClickID) }
        for clickID in clickIDs {
            guard let rows = try? await storagePort.fetchRosterCiphertext(clickID: clickID) else { continue }
            if rows.contains(where: { $0.personID == personID }) { return true }
        }
        return false
    }

    /// Re-import / re-enrol an ALREADY-enrolled owned person, REUSING their existing content key — the
    /// load-bearing fix for the cross-account recognition failure (issue #496/#507, honouring ADR-0020:
    /// "re-enrolment reuses the content key, never re-mints").
    ///
    /// ## Why this exists
    ///
    /// The first-enrolment path (`sealEnrolment`) mints a FRESH content key. If a re-import / re-enrol /
    /// reinstall ran that path again for a person who already has a server record, it would mint CK', re-write
    /// only the vault + family-Click wraps under CK', and STRAND every peer / school Click's wrap on the OLD
    /// content key — so a peer who unwraps the old CK can no longer open the now-re-keyed face and silently
    /// stops recognising the child (the "only the peer fails" signature). The content key seals only STATIC
    /// enrolment data (embedding + name + age band); it must be minted ONCE and reused forever.
    ///
    /// ## What it does
    ///
    /// 1. Recovers the person's EXISTING content key VAULT-FIRST (the owner-private wrap, home-Click-
    ///    independent — the same robust recovery `sealDisplayName` / `resyncOwnedPerson` use). Never re-minted.
    /// 2. **VALIDATES** (issue #496/#507, condition C5) that the recovered content key actually OPENS one of
    ///    the person's EXISTING server embeddings before re-sealing anything under it — a divergent key would
    ///    write wraps that open nothing, which IS the defect. A divergence FAILS LOUD with
    ///    `DivergentContentKeyError`; nothing is written. (The no-witness carve-out validates trivially.)
    /// 3. Re-seals the supplied templates + name + age band under that SAME content key and replaces the
    ///    server embeddings in place (`clearStaleSlots` → `store_embedding`), exactly as `resyncOwnedPerson`
    ///    does — the existing vault + EVERY Click group wrap keep opening the new ciphertexts unchanged.
    ///    Name/age are re-sealed too so a re-import refreshes them under the canonical key without re-minting.
    ///
    /// Ordering mirrors `resyncOwnedPerson`: the content-key recovery + validation read the CURRENT embedding
    /// rows, so they run BEFORE `clearStaleSlots`; the caller supplies the clear so it runs in the correct
    /// window (after recovery, before the re-store). Returns the re-sealed name + age ciphertext so the caller
    /// can push them via `update_person` (the embeddings are written here).
    ///
    /// **Fail loud, never silently key-less.** Throws `notBootstrapped` (never a fresh key),
    /// `GroupKeyService.RecoveryError.contentKeyNotRecovered` when the existing content key cannot be recovered
    /// at all, and `DivergentContentKeyError` when the recovered key fails the embedding-witness validation —
    /// so a re-import that cannot prove key continuity ABORTS rather than re-keying the person and stranding
    /// peer wraps. The caller owns the §4.6 zeroing of the plaintext templates.
    @discardableResult
    func reuseExistingEnrolment(
        personID: UUID,
        homeClick clickID: UUID,
        templates: [Data],
        displayName: String,
        ageBand: AgeBand,
        modelVersion: String,
        clearStaleSlots: () async throws -> Void
    ) async throws -> ReusedEnrolment {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        _ = identityKey   // bootstrap gate; recovery + the group path use the held key

        // 0. EMPTY-TEMPLATE GUARD (F2, #496/#507): `clearStaleSlots` (reenroll_person) UNCONDITIONALLY
        //    DELETEs every server embedding before the re-store. An empty supplied set would delete the
        //    biometric and restore nothing — an irreversible wipe. Refuse it loudly BEFORE touching the
        //    server. (A SHORTER-than-server-side set is also a shrink we don't want silently, but the
        //    server slot count isn't read on this path today — see EmptyTemplateSetError's TODO.)
        guard !templates.isEmpty else {
            throw EmptyTemplateSetError(personID: personID)
        }

        // 1. Recover the EXISTING content key — vault-first, home-Click-independent. Never re-minted.
        let contentKey = try await recoverOwnedContentKeyVaultFirst(personID: personID, homeClick: clickID)

        // 2. VALIDATE (C5, #496/#507): prove the recovered key opens an existing server embedding BEFORE
        //    re-sealing anything under it. A divergent key would persist wraps that open nothing — the
        //    defect. The witness must be ROBUST: recovery is vault-based (home-Click-independent), so the
        //    home Click's roster can legitimately be EMPTY for this person (the #337/#472 stale/duplicate-
        //    home-Click reinstall case) while the person's embeddings live under a DIFFERENT Click. So gather
        //    the person's embedding ciphertexts across EVERY Click the owner holds a key for.
        let witnesses = await personEmbeddingWitnesses(personID: personID, homeClick: clickID)

        // 2a. WITNESS-READ-FAILURE HARD ABORT (F1, #496/#507): an EMPTY witness set is the validator's
        //     no-witness carve-out — but ONLY a GENUINELY server-empty person (all reads succeeded, found
        //     nothing) may relax validation. If a witness read FAILED transiently, an empty set is untrusted:
        //     relaxing here would let a DIVERGENT recovered key (a wrong-but-openable vault wrap, or the
        //     group-fallback path) pass, and the irreversible clear+re-key would proceed — strictly worse than
        //     the bug. So when there is no witness AND a read failed, ABORT before any clear; never relax on a
        //     read failure. (Once at least one witness was read, the validator itself decides — and a real
        //     divergence below fails loud regardless.)
        if witnesses.ciphertexts.isEmpty && !witnesses.allReadsSucceeded {
            throw WitnessReadFailedError(personID: personID, clickID: clickID)
        }
        guard ContentKeyEmbeddingValidator.keyOpensEmbedding(
            contentKey, against: witnesses.ciphertexts, personID: personID) else {
            throw DivergentContentKeyError(personID: personID, clickID: clickID)
        }

        // 3. Re-seal templates + name under the SAME content key. The vault + every group wrap are untouched
        //    and still open these ciphertexts ("one embedding, many locks").
        let ciphertexts = try vaultCrypto().resealTemplateSet(templates, under: contentKey)
        let nameCiphertext = try vaultCrypto().sealField(Data(displayName.utf8), with: contentKey)

        // 4. Clear the stale embedding slots (after recovery + validation, before the re-store) so a
        //    now-shorter set drops orphaned higher-index rows.
        try await clearStaleSlots()

        // 5. Write the fresh ciphertexts into the clean slots (store_embedding only — no wrap re-write,
        //    the content key is unchanged).
        try await storagePort.restoreOwnedTemplateCiphertexts(
            personID: personID, templateCiphertexts: ciphertexts, modelVersion: modelVersion)

        // 6. EAGER HEAL (C4), BEST-EFFORT (F4): re-wrap the (unchanged) content key across every Click the
        //    owner can key, so any peer/school wrap stranded by a PRIOR re-mint (before this fix shipped) is
        //    corrected now. The embeddings are ALREADY re-stored under the unchanged key by step 5, so the
        //    person recognises regardless — this heal is pure CONVERGENCE, not part of the re-import's success
        //    contract. A transport hiccup here must not fail an otherwise-complete re-import (matching the
        //    opt-in posture). Caught + logged (privacy-safe); the next reconcile / re-import retries it. Pass
        //    the already-recovered+validated key so the heal re-wraps provably the SAME key.
        do {
            try await reWrapContentKeyAcrossAllClicks(
                personID: personID, homeClick: clickID, contentKey: contentKey)
        } catch {
            CryptoCoreLog.durability.error(
                "Re-import re-stored person \(personID, privacy: .public) under the reused content key, but the eager all-Click heal failed (will retry on next reconcile): \(String(describing: error), privacy: .public)")
        }

        return ReusedEnrolment(displayNameCiphertext: nameCiphertext)
    }

    /// The robust witness set for the C5 content-key validation (#496/#507): a person's embedding ciphertexts
    /// gathered across EVERY Click the owner currently holds a group key for, PLUS whether every witness read
    /// actually SUCCEEDED. The success flag is load-bearing (the F1 data-loss fix): an EMPTY witness set means
    /// two structurally different things —
    ///   * **genuinely server-empty** (every read SUCCEEDED, found no embedding anywhere) → the legitimate
    ///     no-witness case the validator's carve-out is for; or
    ///   * **could-not-read** (a read FAILED transiently) → the validation must NOT be relaxed, because a
    ///     divergent recovered key would then pass and the irreversible clear+re-key would proceed.
    /// The caller distinguishes them via `allReadsSucceeded` and HARD-ABORTS before any clear when a read
    /// failed and no witness was obtained. (Recovery is vault-based and home-Click-independent, so the witness
    /// must be too — a stale/empty home Click alone is not "server-empty".)
    struct PersonEmbeddingWitnesses {
        /// The embedding ciphertexts read (across all readable Clicks); de-dup is the validator's job.
        var ciphertexts: [Data]
        /// `false` if the exposure enumeration OR any per-Click roster read failed — so an empty `ciphertexts`
        /// cannot be trusted as "server-empty". `true` only when every attempted read completed.
        var allReadsSucceeded: Bool
    }

    private func personEmbeddingWitnesses(personID: UUID, homeClick homeClickID: UUID) async -> PersonEmbeddingWitnesses {
        var allReadsSucceeded = true
        var clickIDs = Set<UUID>()
        do {
            clickIDs = Set(try await storagePort.listMyPeopleClickExposure(personID: personID).map(\.clickID))
        } catch {
            allReadsSucceeded = false   // could not enumerate the person's Clicks → an empty witness is untrusted
        }
        clickIDs.insert(homeClickID)
        var ciphertexts: [Data] = []
        for clickID in clickIDs {
            do {
                let rows = try await storagePort.fetchRosterCiphertext(clickID: clickID)
                ciphertexts.append(contentsOf: rows.filter { $0.personID == personID }.map(\.embeddingCiphertext))
            } catch {
                allReadsSucceeded = false   // a roster read failed → an empty witness is untrusted
            }
        }
        return PersonEmbeddingWitnesses(ciphertexts: ciphertexts, allReadsSucceeded: allReadsSucceeded)
    }

    /// The re-sealed PII a `reuseExistingEnrolment` produces — the display NAME under the person's EXISTING
    /// content key, base64-ready for `update_person`. The embeddings are written by `reuseExistingEnrolment`
    /// itself; only the name ciphertext is returned for the caller to sync. (The age band is NOT re-sealed on
    /// the re-import path: the writer hardcodes the default age band and only syncs the name, so re-sealing an
    /// age-band ciphertext nobody pushes was dead code with a latent clobber risk — F5.)
    struct ReusedEnrolment: Equatable {
        var displayNameCiphertext: Data
    }

    /// Raised when a re-import / re-enrol is handed an EMPTY template set (issue #496/#507, F2). Surfaced
    /// loudly so the re-import ABORTS before `reenroll_person` (which unconditionally DELETEs every server
    /// embedding) can wipe the biometric and restore nothing. The person keeps their existing biometric.
    /// TODO(#496): also refuse a set SHORTER than the server's current slot count once that count is read on
    /// this path — a re-import must never silently shrink a biometric, only the empty case is guarded today.
    struct EmptyTemplateSetError: Error, Equatable { let personID: UUID }

    /// Raised when the C5 content-key validation could obtain NO witness embedding AND a witness read FAILED
    /// transiently (issue #496/#507, F1). An empty witness set must relax validation ONLY for a genuinely
    /// server-empty person (all reads succeeded); on a read failure it is untrusted, so a divergent recovered
    /// key could otherwise pass and the irreversible clear+re-key would proceed. Surfaced loudly so the
    /// re-import ABORTS before any clear; the existing wraps stand and the next attempt retries.
    struct WitnessReadFailedError: Error, Equatable { let personID: UUID; let clickID: UUID }

    /// Raised when a re-import / re-enrol recovers a content key that FAILS to open the person's existing
    /// server embeddings — the bytes DIVERGE from the one the embeddings were sealed under (issue #496/#507).
    /// Surfaced loudly so the re-import ABORTS before re-sealing or storing any wrap of a divergent key (which
    /// would strand peer Click wraps); the person keeps their working content key, and the write is retried.
    struct DivergentContentKeyError: Error, Equatable { let personID: UUID; let clickID: UUID }

    // MARK: - Re-wrap an owned person's content key across ALL their Clicks — atomically (#496/#507, C2/C3/C4)

    /// Re-wrap an owned person's content key under EVERY Click they are opted into — the VAULT wrap AND each
    /// Click's CURRENT group-key version — in ONE atomic `put_content_key_wraps` call (issue #496/#507,
    /// conditions C2/C3/C4). This is the safety hatch + eager heal: if a content key ever genuinely had to
    /// change (it must not — `reuseExistingEnrolment` prevents that), a SUBSET re-wrap is the #496 defect by
    /// definition, so every wrap is rebuilt together or none is. Run eagerly after a cross-Click opt-in so a
    /// stranded peer wrap is corrected within seconds, not on the owner's next cold launch.
    ///
    /// ## Server-sourced Click enumeration (C2/C3)
    ///
    /// The person's Clicks are enumerated from the SERVER via `list_my_people_click_exposure` (migration 0019)
    /// — never possibly-stale client state. That read is guardianship-gated and returns every NON-family Click
    /// the caller's person is opted into, regardless of whether the caller ADMINS it — so this covers a
    /// non-admin guardian's child in a school / peer Click, the exact harmed party the old admin-only heal
    /// structurally missed (C3). The HOME (family) Click is added explicitly (the exposure read excludes it) so
    /// the family wrap is rebuilt alongside the peer wraps. The vault wrap is always rebuilt.
    ///
    /// ## Atomic across the Clicks the owner can key; skip (don't poison) the ones it can't (C2 / C6)
    ///
    /// For each Click the wrap is computable only if the account HOLDS the current group-key version. The
    /// enumeration is OPT-IN-scoped, not membership-scoped, so it can list a Click the owner is correctly OFF
    /// (removed + rotated) — for which the child is rightly no longer recognised (a forward-only-revocation
    /// limit, C6). Such a Click is SKIPPED and logged (privacy-safe), NOT treated as a failure: the owner
    /// cannot mint a wrap under a key it doesn't hold, and refusing to heal the Clicks it CAN key just because
    /// of one it can't would be self-poisoning (the #507 brittleness the review caught). What stays
    /// ALL-OR-NOTHING is the set the owner CAN key: the vault wrap + every held-key Click are written in ONE
    /// atomic `put_content_key_wraps` transaction, so a subset re-wrap AMONG WRITABLE Clicks (the #496 defect)
    /// can never happen. The skipped Clicks' stale wraps simply stand; the existing fail-loud
    /// `undecryptablePersonIDs` signal (C6) surfaces any residual masked corruption on the read side.
    ///
    /// **Fail loud only where it matters.** Throws `notBootstrapped` (never a fresh key) and
    /// `GroupKeyService.RecoveryError.contentKeyNotRecovered` if the content key can't be recovered at all
    /// (nothing to heal with). A Click with no held key is logged + skipped, never a throw — so the heal of a
    /// landed opt-in / re-import is never blocked by a Click the owner is legitimately off.
    ///
    /// This is the `CrossClickOptInCrypto` protocol entry point — it recovers the content key vault-first.
    /// The re-import path, which has ALREADY recovered + validated the key, calls
    /// `reWrapContentKeyAcrossAllClicks(personID:homeClick:contentKey:)` to avoid a second vault fetch.
    func reWrapContentKeyAcrossAllClicks(personID: UUID, homeClick homeClickID: UUID) async throws {
        let contentKey = try await recoverOwnedContentKeyVaultFirst(personID: personID, homeClick: homeClickID)
        try await reWrapContentKeyAcrossAllClicks(personID: personID, homeClick: homeClickID, contentKey: contentKey)
    }

    /// The re-wrap with the content key ALREADY in hand — the re-import path passes the key it recovered +
    /// validated, avoiding a second vault fetch + Enclave unwrap and guaranteeing the heal re-wraps the SAME
    /// key it validated. Same skip-don't-poison semantics as the protocol entry point above.
    func reWrapContentKeyAcrossAllClicks(
        personID: UUID, homeClick homeClickID: UUID, contentKey: SymmetricKey
    ) async throws {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        _ = identityKey

        // 1. Enumerate the person's Clicks from the SERVER (guardianship-gated; excludes family). The home
        //    Click is added explicitly so the family wrap is rebuilt in the same atomic call.
        let exposure = try await storagePort.listMyPeopleClickExposure(personID: personID)
        var clickIDs = Set(exposure.map(\.clickID))
        clickIDs.insert(homeClickID)

        // 2. Build the wraps[] array: the vault wrap + one group wrap per Click the owner HOLDS the key for.
        //    Build all wraps BEFORE any write (so a transport error part-way writes nothing). A Click with no
        //    held key is skipped + logged (the owner is off that roster — an acceptable forward-only limit),
        //    never aborting the heal of the Clicks it can key.
        var wraps: [ContentKeyWrapEntry] = [
            .vault(wrappedContentKey: try vaultCrypto().wrapContentKeyUnderVault(contentKey))
        ]
        for clickID in clickIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let version = try await heldGroupKeyVersion(forClick: clickID) else {
                // The owner holds no key for this Click — it is correctly off that roster (forward-only
                // revocation). Skip it; do NOT poison the heal of the writable Clicks. Privacy-safe log.
                CryptoCoreLog.durability.error(
                    "Content-key re-wrap SKIPPED Click \(clickID, privacy: .public) for person \(personID, privacy: .public): the account holds no group key for it (off that roster, forward-only limit). The other Clicks are still re-wrapped atomically.")
                continue
            }
            let groupWrap = try BlobCrypto.wrap(contentKey, under: version.key.symmetricKey)
            wraps.append(.group(groupKeyVersionID: version.versionID, wrappedContentKey: groupWrap))
        }

        // 3. ONE atomic put_content_key_wraps call — the vault wrap + every held-key Click, in a single
        //    transaction (no subset among the writable Clicks).
        try await storagePort.storeContentKeyWraps(personID: personID, wraps: wraps)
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
        // VAULT-FIRST, to stay aligned with how the NAME and age band are sealed (`sealDisplayName` /
        // `sealAgeBand` both go through `recoverOwnedContentKeyVaultFirst`). The old path recovered the
        // content key ONLY from the source family-Click's group wrap, on the assumption it always equals
        // the vault wrap ("one embedding, many locks"). That assumption breaks when the source family Click
        // is stale/duplicate (#337, which a reinstall can re-trigger via the home-Click provisioning gotcha):
        // the group wrap then holds a DIFFERENT content key than the vault wrap, so the opt-in wrapped the
        // wrong key under the target Click and the opted person's NAME could not be opened there (#472).
        // Recovering vault-first wraps the SAME canonical content key the name was sealed under; it falls
        // back to the source-Click group recovery, so it is strictly more robust than before.
        try await recoverOwnedContentKeyVaultFirst(personID: personID, homeClick: familyClickID)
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

        // VALIDATE-BEFORE-SHARE (issue #503). Admit is the CARRIER of the #502 byte-divergence class: it
        // unwraps the admin's OWN current group key and hands it to the new member, then escrows it. If the
        // admin's held bytes ever DIVERGE from the bytes the Click's content was sealed under, an unguarded
        // admit would PROPAGATE the bad key to the new member AND re-escrow it — so BOTH members then hold a
        // key that decrypts nothing. So before anything is shared or escrowed, prove the current key opens a
        // roster content wrap for its version (authenticated AES-GCM throws on a wrong key). A divergent key
        // ABORTS the admit loud: nothing is wrapped for the new member, nothing is re-escrowed, and the
        // caller MUST NOT proceed to `admit_member` (the membership flip). A childless Click with no
        // opted-in content to witness validates trivially (the #502 no-witness carve-out — it can still be
        // shared). The roster read failing is treated as "cannot prove safe" → abort this admit (it heals
        // when the roster syncs), never a silent share.
        let rosterRows = try await storagePort.fetchRosterCiphertext(clickID: clickID)
        guard GroupKeyContentValidator.keyOpensContent(
            current.key.symmetricKey, forVersionID: current.versionID, against: rosterRows, clickID: clickID)
        else {
            CryptoCoreLog.durability.error(
                "Admit ABORTED for Click \(clickID, privacy: .public): the admin's held current group key (version \(current.version, privacy: .public)) does NOT decrypt this Click's content — a DIVERGENT key (issue #502/#503). Refusing to propagate it to the new member or re-escrow it; the membership flip must NOT proceed. Re-key the Click (re-admit) to heal.")
            #if DEBUG || MYCLICK_DEVELOPER
            // Share-diag (#503): the admin caught its OWN held key as divergent at admit time. Record the
            // held-key fingerprint + a witness wrap so a device read confirms the byte-divergence on this
            // phone (and can be compared against the new member's phone).
            ShareDiagnostic.record(
                clickID: clickID, reason: "admit.validateFailed",
                heldKey: current.key.symmetricKey, heldVersion: current.version,
                witnessContentWrap: rosterRows.first(where: { $0.groupKeyVersionID == current.versionID })?.wrappedContentKey)
            #endif
            throw DivergentGroupKeyError(clickID: clickID, version: current.version)
        }

        try await groupKeyService().distributeCurrentKey(
            toNewMember: newMemberID, currentVersion: current, inClick: clickID)

        // ADR-0019 Option B (site 2 — admit-as-admin): the admin holds the current key; escrow it
        // under the vault key too (idempotent), so this admin's durability covers the current version.
        // Best-effort — never blocks the admit; a failure is logged inside the service. The key was just
        // validated above, so this re-escrow can only write a key proven to open the content (#503 A2 also
        // guards `backUpGroupKey` itself for any other escrow site).
        await backUpGroupKey(current.key, versionID: current.versionID, clickID: clickID, validatedRosterRows: rosterRows)
        NotifKeyCacheRefresher.scheduleRefresh()
    }

    // MARK: - Admin: rotate the group key on member removal / leave (§6.4, §9, §9.6)

    /// Rotate the Click's group key — the engine of revocation (PROTOCOL.md §6.4, §9). The admin's
    /// device does ALL the crypto: it mints a fresh group key, wraps it for every REMAINING active
    /// member (the removed account is excluded → locked out, §9.1), re-wraps the opted-in roster's
    /// content keys under the new version, and re-seals the group-key-sealed PII (the Click name +
    /// each member name) under the new key (§9.6). The server then additionally revokes live invites
    /// and deletes the removed member's old wraps (defence in depth).
    ///
    /// Call this RIGHT AFTER the membership state flip:
    ///   * REMOVE — the admin flips the target 'removed' (`remove_member`), then calls this with
    ///     `removedAccountID:` set. The removed member loses access at once (forward-immediate).
    ///   * LEAVE-completion — an admin completing a rotation owed by a prior leave (the leaver could
    ///     not rotate) calls this with `removedAccountID: nil` — the leaver's 'left' membership
    ///     already excludes them from the active-member list, so they receive no new key.
    ///
    /// **Fail loud.** Throws `notBootstrapped` if the admin's identity key isn't established, and
    /// `NoCurrentGroupKeyError` if the admin holds no group key for the Click (it cannot rotate a key
    /// it doesn't hold). A stale-version rejection (a racing admin won, §6.5) propagates from the RPC
    /// so the caller can refetch + retry. The membership flip having already landed, a failed rotation
    /// means the Click is in the honest "needs rotation" state — the caller surfaces it.
    @discardableResult
    func rotateGroupKey(forClick clickID: UUID, removedAccountID: UUID?) async throws -> DistributedGroupKey {
        guard let identityKey else { throw CryptoCoreError.notBootstrapped }
        // 1. Recover the version the admin currently holds — the OLD key (used to decrypt names for
        //    re-seal and to recover roster content keys) and the expectedVersion for the rotation.
        guard let current = try await heldGroupKeyVersion(forClick: clickID) else {
            throw NoCurrentGroupKeyError(clickID: clickID)
        }

        // 2. Gather the re-seal inputs (admin-gated read): the Click name + each ACTIVE member's
        //    account_id, identity pubkey, and member-name ciphertext/version under the OLD key.
        let inputs = try await groupKeyService().reSealInputs(clickID: clickID)

        // 3. The REMAINING members = the active members minus the removed account. A member with no
        //    published / malformed pubkey is skipped from the new-key distribution (they could not
        //    unwrap it anyway); they will need re-keying when they republish — fail-closed, not a
        //    silent grant. The removed account is never in this list.
        var remainingMembers: [(accountID: UUID, identityPublicKey: P256.KeyAgreement.PublicKey)] = []
        var memberNames: [GroupKeyService.MemberNameInput] = []
        for row in inputs.members where row.accountID != removedAccountID {
            memberNames.append(GroupKeyService.MemberNameInput(
                accountID: row.accountID,
                oldNameCiphertext: row.memberNameCiphertext,
                currentVersion: row.memberNameVersion))
            guard let pubkeyData = row.identityPublicKey,
                  let pubkey = try? P256.KeyAgreement.PublicKey(x963Representation: pubkeyData) else {
                continue   // unpublished / malformed pubkey → cannot wrap the new key for them yet
            }
            remainingMembers.append((accountID: row.accountID, identityPublicKey: pubkey))
        }

        // 4. Recover every opted-in person's content key (under the held keys) to carry over.
        let contentKeyMap = try await groupKeyService().recoverAllContentKeys(clickID: clickID, identity: identityKey)
        let rosterContentKeys = contentKeyMap.map { (personID: $0.key, contentKey: $0.value) }

        // 5. Rotate: mint + wrap + re-wrap + re-seal, atomically server-side. The removed member's
        //    old wraps are deleted server-side via removedAccountID.
        let rotated = try await groupKeyService().rotate(
            clickID: clickID,
            expectedVersion: current.version,
            oldGroupKey: current.key,
            remainingMembers: remainingMembers,
            rosterContentKeys: rosterContentKeys,
            clickNameCiphertext: inputs.clickNameCiphertext,
            memberNames: memberNames,
            removedAccountID: removedAccountID)

        // 6. ADR-0019 Option B (site 3 — rotation): escrow the NEW (live) key under the vault key, so
        //    recovery re-wraps the LATEST version — the one the roster is now sealed under — not a stale
        //    one. The new key is threaded out of `rotate`. Best-effort — never undoes the rotation.
        if let newGroupKey = rotated.newGroupKey {
            await backUpGroupKey(newGroupKey, versionID: rotated.versionID, clickID: clickID)
        }
        NotifKeyCacheRefresher.scheduleRefresh()
        return rotated
    }

    /// Raised when an admin tries to admit a member to a Click for which the admin holds no group
    /// key — there is nothing to distribute. Surfaced loudly so the admit orchestration aborts
    /// before flipping the membership active (no keyless member, §6.2).
    struct NoCurrentGroupKeyError: Error, Equatable { let clickID: UUID }

    /// Raised when an admin's HELD current group key is proven NOT to decrypt the Click's content at
    /// admit time (issue #502/#503 — the byte-divergence class). Admit is the carrier: propagating a
    /// divergent key would key the new member to nothing AND re-escrow the breakage. Surfaced loudly so
    /// the admit orchestration ABORTS before wrapping for the new member, before escrowing, and before
    /// flipping the membership active. The Click must be re-keyed (re-admit) to heal.
    struct DivergentGroupKeyError: Error, Equatable { let clickID: UUID; let version: Int }

    enum CryptoCoreError: Error, Equatable {
        case notBootstrapped
    }
}
