import Foundation
import RecognitionKit

/// The narrow person-provisioning surface the enrolment writer depends on (data-model.md §7.3).
///
/// Mirrors `AccountProvisioningApi` / `ClickProvisioningApi`: it names exactly the family-2
/// method the writer calls — `create_person`, which server-side also mints the caller's
/// `primary` guardianship — so the enrol-to-backend orchestration can be unit-tested with a
/// test double instead of a live `SupabaseClient`. `ApiClient` already implements
/// `createPerson`, so the conformance adds nothing to its behaviour.
///
/// The phone owns the person id (migration 0013): the caller passes the client-generated id
/// and `create_person` is idempotent on it (first call creates, a guardian retry no-ops), so
/// the returned id always equals the passed `id`. That is what makes the enrolment write
/// resumable and retry-safe — a retry finishes the SAME person, never a duplicate.
protocol PersonProvisioningApi {
    /// Register a person, passing the display name AND the age band as BASE64 CIPHERTEXT (both sealed
    /// under the person's content key, E2EE at rest — migrations 0020 + 0025). A plaintext name or
    /// age band is NEVER sent; the server decodes the ciphertexts in-SQL and stores only ciphertext.
    /// `ageBandCiphertextBase64` is `nil` when the age band is unset (the default enrolment case).
    @discardableResult
    func createPerson(id: UUID, displayNameCiphertextBase64: String, isSelf: Bool, ageBandCiphertextBase64: String?) async throws -> UUID

    /// Edit an already-registered person's display name (the `update_person` RPC, guardian-gated),
    /// passing the new name as BASE64 CIPHERTEXT (sealed under the person's content key). Distinct
    /// from `create_person`'s fire-once registration: a rename happens AFTER the person exists on
    /// the backend, so it must be replayable on every save/edit. This is the seam the enrolment
    /// writer's `syncDisplayName` calls; tests record it via a mock conformer.
    func updateDisplayName(personID: UUID, displayNameCiphertextBase64: String) async throws

    /// Clear an already-registered person's stale embedding slots ahead of re-storing a fresh
    /// template set (the `reenroll_person` RPC, guardian-gated). Distinct from `create_person`: a
    /// re-enrolment happens AFTER the person exists, when their looks change (a look added /
    /// removed / re-captured), so it must be replayable. This is the seam the enrolment writer's
    /// `resyncBiometrics` calls before re-storing the re-sealed ciphertexts; tests record it.
    func reenroll(personID: UUID) async throws
}

extension ApiClient: PersonProvisioningApi {
    /// Forward the protocol's name-only edit to the full `update_person` RPC, leaving the age band
    /// unchanged (`nil`). The name crosses as base64 ciphertext (migration 0020).
    func updateDisplayName(personID: UUID, displayNameCiphertextBase64: String) async throws {
        try await updatePerson(personID: personID, displayNameCiphertextBase64: displayNameCiphertextBase64, ageBandCiphertextBase64: nil)
    }

    /// Forward the protocol's re-enrolment clear to the `reenroll_person` RPC (data-model.md §7.3),
    /// which deletes the person's existing embedding rows so the re-stored set lands in clean slots.
    func reenroll(personID: UUID) async throws {
        try await reenrollPerson(personID: personID)
    }
}

/// The narrow OWNED-people read surface the name-backfill depends on (migration 0020).
///
/// `fetch_my_persons` is guardianship-gated server-side: it returns ONLY the caller's OWN people
/// (self + the dependents they enrolled), each with a `name_needs_backfill` flag that is the
/// server's truth about whether the stored display name is still unencrypted (NULL ciphertext).
/// Named as a protocol so the backfill is unit-testable with a double; `ApiClient` already
/// implements `fetchMyPersons`, so the conformance adds nothing.
protocol MyPersonsReadApi: Sendable {
    func fetchMyPersons() async throws -> [MyPersonRow]
}

extension ApiClient: MyPersonsReadApi {}

/// The narrow opt-in / approval surface the enrolment writer depends on (data-model.md §7.5).
///
/// `opt_in_person` is the guardian half of a two-sided grant (it mints a PENDING opt-in);
/// `approve_optin` is the admin half (it admits the person into the Click's recognition
/// roster). The writer NO LONGER calls these in the atomic enrol path (`enrol_person` folds the
/// opt-in + auto-approve into its single transaction); the seam is retained because other callers
/// (the cross-Click opt-in) drive it, and the existing tests record it. `ApiClient` already
/// implements both, so the conformance adds nothing.
protocol OptInApi {
    @discardableResult
    func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID
    func approveOptin(optinID: UUID) async throws
}

extension ApiClient: OptInApi {}

/// The narrow ATOMIC-enrolment surface the writer depends on (migration 0036).
///
/// `enrol_person` is the single transactional self-family enrol commit: ONE RPC that inserts the
/// person + the caller's primary guardianship + every embedding + the vault content-key wrap + an
/// APPROVED opt-in + the group content-key wrap, all-or-nothing. It replaces the old non-atomic
/// sequence (create_person → store_embedding × N → put_content_key_wraps[vault] → opt_in_person →
/// approve_optin → put_content_key_wraps[group]) so a mid-flow failure can no longer leave the
/// server half-written. Named as a protocol so the writer is unit-testable with a double; the
/// client computes ALL crypto in memory and hands this seam only ciphertext + opaque wraps + ids.
/// `ApiClient` already implements `enrolPerson`, so the conformance adds nothing.
protocol AtomicEnrolApi {
    @discardableResult
    func enrolPerson(
        id: UUID,
        displayNameCiphertextBase64: String,
        ageBandCiphertextBase64: String?,
        isSelf: Bool,
        clickID: UUID,
        groupKeyVersionID: UUID,
        embeddings: [EnrolEmbedding],
        vaultWrappedContentKeyBase64: String,
        groupWrappedContentKeyBase64: String,
        modelVersion: String
    ) async throws -> UUID
}

extension ApiClient: AtomicEnrolApi {}

/// Writes a freshly-enrolled person to the backend as end-to-end-encrypted ciphertext and opts
/// them into the account's HOME (family) Click — the Slice-2 dual-write. (Recognition reads the
/// premises-scoped union of all the photographer's can_capture Clicks separately; this write is
/// about the enrolment TARGET — the family Click — not the camera's recognition context.)
///
/// ## What it does (additive to the existing local-roster write)
///
/// On the FIRST save of a given enrolment session it (ATOMIC enrolment, migration 0036):
///   1. computes ALL crypto IN MEMORY, before ANY network write: seals the per-pose embeddings +
///      the display name + the age band under ONE fresh content key, wraps that key under the
///      account vault key, fetches the held home-Click group-key version (FAIL LOUD if none —
///      nothing is sent), and computes the `.group` wrap of the SAME content key under that
///      version. The plaintext templates are ZEROED the instant they're sealed (§4.6);
///   2. makes ONE transactional RPC — `enrol_person` — handing it only ciphertext + opaque wraps
///      + ids: the person id (client-owned, migration 0013), the sealed name + age ciphertext,
///      every embedding ciphertext, the vault wrap, the group wrap, and the held group-key
///      version. The server, in a single transaction, inserts the person + the caller's primary
///      guardianship + every embedding + an APPROVED opt-in + both content-key wraps — ALL or
///      NOTHING. A mid-flow failure leaves NO server state (a partial commit is impossible);
///   3. only on SUCCESS does the CALLER write the local roster (local-write-last) — so a failure
///      leaves no local entry either, and the lying "in My Family but half-written on the server"
///      half-state the old non-atomic sequence produced is structurally impossible.
///
/// `enrol_person` collapses the old sequence (create_person → store_embedding × N →
/// put_content_key_wraps[vault] → opt_in_person → approve_optin → put_content_key_wraps[group])
/// into one commit. The inline auto-approve is correct ONLY for the account's OWN family Click —
/// the server gates `enrol_person` on the caller being that Click's admin; a someone-else's-Click
/// opt-in still routes through the granular `opt_in_person` + the admin's approval queue (untouched).
///
/// ## Fire-once
///
/// The enrolment flow auto-saves repeatedly under one stable session id (leave / review / Next),
/// so the writer is keyed by the person's id: the first call for a person does the full backend
/// write and remembers it; later calls for the SAME person short-circuit in-process (no re-enrol,
/// no duplicate roster rows). Because the phone owns the id and `enrol_person` is idempotent on
/// that id, even a write that escapes the in-process guard (a fresh process retrying a
/// previously-failed save) resumes the SAME person rather than duplicating it.
///
/// ## Fail loud
///
/// Any error from the crypto seal/wrap, the held-group-key fetch, or the single `enrol_person`
/// RPC propagates to the caller; nothing is swallowed (CLAUDE.md "no silent fallbacks"). The UI
/// surfaces a curated message via `AuthDiagnostics`, writes NO local roster entry on failure, and
/// never silently falls back to a local-only write without telling the user.
actor EnrolmentBackendWriter {
    private let crypto: CryptoCore
    private let personApi: PersonProvisioningApi
    private let optInApi: OptInApi
    /// The single transactional self-family enrol seam (`enrol_person`, migration 0036) — the only
    /// backend WRITE `write` makes. Computing all crypto in memory and sending it in one RPC is what
    /// makes the enrol atomic (the server commits all-or-nothing).
    private let enrolApi: AtomicEnrolApi
    private let homeClick: HomeClickStore
    /// The OWNED-people read used by the name backfill to find which of the account's persons still
    /// have an unencrypted server name (`name_needs_backfill`). Guardianship-gated server-side, so it
    /// only ever returns persons this account owns — exactly the set whose names it can re-seal.
    private let myPersonsApi: MyPersonsReadApi

    /// The set of person ids already written to the backend in THIS process — the in-process
    /// fire-once guard for the repeated auto-saves of one enrolment session. A member means
    /// "this person is already on the backend"; the writer short-circuits and does not
    /// re-`create_person`. The phone owns the person id (migration 0013), so the durable
    /// cross-launch story needs no id reconciliation — the local id IS the server id — and a
    /// retry that escapes this in-process guard (a fresh process) resumes the SAME person
    /// because `create_person` is idempotent on that id.
    private var writtenPersonIDs: Set<UUID> = []

    /// Test-only observation seam for the §4.6 zeroing: invoked with the template buffers
    /// IMMEDIATELY AFTER they are zeroed in place, so a test can assert they were actually wiped
    /// (every byte 0) before being dropped. Production leaves this nil — it is a verification hook,
    /// not behaviour. It hands back the already-zeroed scratch (never live biometrics).
    private let onTemplatesZeroed: (@Sendable ([Data]) -> Void)?

    init(crypto: CryptoCore = Backend.crypto,
         personApi: PersonProvisioningApi = Backend.api,
         optInApi: OptInApi = Backend.api,
         enrolApi: AtomicEnrolApi = Backend.api,
         homeClick: HomeClickStore = AppSettingsHomeClickStore(),
         myPersonsApi: MyPersonsReadApi = Backend.api,
         onTemplatesZeroed: (@Sendable ([Data]) -> Void)? = nil) {
        self.crypto = crypto
        self.personApi = personApi
        self.optInApi = optInApi
        self.enrolApi = enrolApi
        self.homeClick = homeClick
        self.myPersonsApi = myPersonsApi
        self.onTemplatesZeroed = onTemplatesZeroed
    }

    /// Raised when the home Click is set but the account holds no group key for it — opt-in
    /// cannot proceed without a held group key to wrap the content key under, so we fail loud
    /// rather than write embeddings that no member (not even self) could ever decrypt.
    struct NoHeldGroupKeyError: Error { let clickID: UUID }

    /// Raised when there is no home (family) Click stamped for the account. Slice 1 mints a family
    /// Click on first sign-in, so this should not happen in the running app; we surface it
    /// loudly rather than silently storing embeddings that are opted into nothing. (Self-enrolment
    /// always opts into the HOME Click — recognition's premises-scoped union is a separate concern.)
    struct NoHomeClickError: Error { let accountID: UUID }

    /// Raised (#496) when the re-enrolment write recovered the person's existing content key but that key
    /// opens NONE of the person's current server embeddings (the write-time self-check, part D, failed).
    /// This is recovery-contamination (#337/#472): the recovered key would not match the embeddings we are
    /// about to leave in place, so the re-store must ABORT rather than corrupt the roster. Distinct from a
    /// genuinely unrecoverable key (`ContentKeyUnrecoverableError`).
    struct ContentKeyDoesNotOpenError: Error, Equatable { let personID: UUID }

    /// Raised (#496 — the adversary's legacy-mint-hole correction) when an owned person has NO recoverable
    /// vault `content_key_wrap` yet DOES have server embeddings already. Minting a FRESH content key over
    /// existing embeddings would re-orphan every peer/school Click's `.group` wrap (the exact #496 defect),
    /// so the write aborts fail-loud instead. The ONLY legitimate mint is a never-before-seen person (no
    /// vault wrap AND no server embeddings).
    struct ContentKeyUnrecoverableError: Error, Equatable { let personID: UUID }

    /// The outcome of a `write`: the canonical person id (== the client-supplied `person.id`,
    /// since the phone owns the id — there is nothing to reconcile), and whether THIS call
    /// actually performed the backend write (vs short-circuited because the person was already
    /// written this process). The caller shows the "Saved securely to your Click" confirmation
    /// only when `newlyWritten` is true, so the repeated auto-saves of one session confirm ONCE.
    struct Result: Equatable {
        let serverPersonID: UUID
        let newlyWritten: Bool
    }

    /// Write `person` to the backend as E2EE ciphertext and opt them into the account's active
    /// Click. Returns the **canonical person id** (== `person.id`, since the phone owns the id —
    /// the caller's local record needs no re-keying) plus whether this call did the write.
    /// Repeated calls for the same `person.id` within this process return `newlyWritten == false`
    /// and do NOT re-write; and because `create_person` is idempotent on that id, a retry that
    /// escapes the in-process guard resumes the SAME person rather than duplicating it.
    ///
    /// - Parameters:
    ///   - person: the freshly-enrolled person (its embeddings are sealed; the plaintext blobs
    ///     derived from them are zeroed after sealing). Its `id` is the canonical person id.
    ///   - accountID: the signed-in account (the guardian + the family-Click admin).
    ///   - modelVersion: the embedder model version stamped on each stored template.
    /// - Returns: the canonical person id (== `person.id`) + whether this call wrote.
    /// - Throws: any backend / crypto error (fail loud), never swallowed.
    @discardableResult
    func write(person: EnrolledPerson, accountID: UUID, modelVersion: String) async throws -> Result {
        // The phone owns the id: the person's own id is canonical end to end (local roster +
        // every backend record). Nothing to reconcile.
        let personID = person.id

        // Fire-once per enrolment session: a later auto-save (leave / review / Next) for the
        // same person short-circuits in-process and does not re-create_person.
        if writtenPersonIDs.contains(personID) {
            return Result(serverPersonID: personID, newlyWritten: false)
        }

        // The Click a self-enrolled person is opted into — the account's HOME (family) Click. No home
        // Click means there is nothing to opt into; fail loud. (Recognition reads the premises-scoped
        // union of all can_capture Clicks separately — this is the enrolment target only.)
        guard let clickID = homeClick.homeClickID(forAccount: accountID) else {
            throw NoHomeClickError(accountID: accountID)
        }

        // ===================== #496: BRANCH ON ALREADY-ENROLLED (REUSE, NEVER RE-MINT) ====================
        // The structural #496 fix (rule R-RE1: one content key per person, recovered vault-first, NEVER
        // re-minted on a re-enrolment). A re-enrolment after a reinstall MUST NOT mint a fresh content key
        // and re-wrap it into only the home Click — that orphans every peer/school Click's `.group` wrap
        // (the original bug). So before deciding mint-vs-reuse we STRICTLY recover the canonical content key
        // from the account's vault wrap (R-RE3: vault-only, fail-loud, NO group-key fallback — a stale /
        // duplicate home Click (#337) must not rescue recovery and feed a wrong key into the re-store).
        //
        //   * key recovered  → ALREADY ENROLLED → route through the RESYNC shape under that recovered key
        //                       (touches ONLY embedding ciphertexts: no wraps, no opt-ins — so every peer /
        //                       school Click's wrap stays valid BY CONSTRUCTION, the key never changed).
        //   * key == nil     → vault wrap genuinely absent → first-enrolment ONLY IF the person has NO
        //                       server embeddings (mint); if absent BUT embeddings exist (legacy/defect),
        //                       ABORT fail-loud (never mint over existing embeddings — that re-orphans peers).
        //
        // A present-but-won't-open vault wrap throws `ContentKeyUnrecoverableError` from the strict recover
        // (a hard fault), so it never reaches either branch.
        let recoveredContentKey = try await crypto.recoverOwnedContentKeyVaultFirstStrict(personID: personID)

        if let contentKey = recoveredContentKey {
            // -------------------- ALREADY ENROLLED → REUSE (resync shape) --------------------
            // Write-time self-check FIRST (#496 part D): the recovered key MUST open at least one of the
            // person's current server embeddings. If it opens none, recovery is contaminated (#337/#472) —
            // abort BEFORE writing rather than re-store ciphertexts under a key the existing wraps don't
            // match. Guards recovery-correctness; the #496 structural guarantee is R-RE1 (never re-mint).
            let opens = try await crypto.verifyContentKeyOpensExistingEmbedding(
                personID: personID, inClick: clickID, contentKey: contentKey)
            guard opens else { throw ContentKeyDoesNotOpenError(personID: personID) }

            // Re-sync the CURRENT template set under the SAME (recovered) content key: clear the stale
            // slots (reenroll_person) and re-store the fresh ciphertexts (store_embedding), re-sealed
            // under the existing key. NO content key is minted, NO wrap is re-written, NO opt-in is
            // touched — so the home Click AND every peer/school Click keep opening this person's
            // embeddings (R-RE1 "one content key per person, never re-minted"). The plaintext templates
            // are zeroed inside `resyncOwnedPerson`'s own `defer` (§4.6), so they never linger here.
            var templates: [Data] = person.embeddings.map(\.blob)
            defer {
                for i in templates.indices { templates[i].resetBytes(in: 0..<templates[i].count) }
                onTemplatesZeroed?(templates)
                templates.removeAll(keepingCapacity: false)
            }
            try await crypto.resyncOwnedPerson(
                personID: personID,
                inClick: clickID,
                templates: templates,
                modelVersion: modelVersion,
                clearStaleSlots: { try await self.personApi.reenroll(personID: personID) })

            writtenPersonIDs.insert(personID)
            return Result(serverPersonID: personID, newlyWritten: true)
        }

        // -------------------- VAULT WRAP ABSENT → MINT (first enrolment) OR ABORT (legacy hole) --------------------
        // The legacy-mint-hole correction (#496): a vault wrap can be genuinely absent for TWO reasons — a
        // never-before-seen person (the legitimate FIRST enrolment, mint), OR a legacy/defect row that has
        // embeddings on the server but no recoverable vault wrap. Minting a fresh key in the SECOND case
        // would re-orphan every peer/school Click (the exact #496 defect), so probe the server FIRST and
        // ABORT fail-loud if embeddings already exist — only a truly empty person mints.
        let alreadyHasEmbeddings = try await crypto.hasServerEmbeddings(personID: personID, inClick: clickID)
        guard !alreadyHasEmbeddings else { throw ContentKeyUnrecoverableError(personID: personID) }

        // ============================ COMPUTE ALL CRYPTO IN MEMORY (FIRST ENROLMENT) ============================
        // The whole point of atomic enrolment: nothing is sent to the backend until EVERY piece the
        // single `enrol_person` RPC needs has been computed locally. A failure in any of these steps
        // (a seal error, a missing held group key, a vault-wrap that won't open) throws BEFORE the
        // RPC, so a crypto failure leaves NOTHING written on the server.

        // 1. Convert the per-pose embeddings to the crypto core's [Data] form. `Embedding.blob`
        //    is exactly the 2048-byte vector the core seals. Held in a `var` so the plaintext
        //    can be zeroed in place after sealing (§4.6 — raw biometrics must not linger).
        var templates: [Data] = person.embeddings.map(\.blob)

        // 2. Seal the templates AND the display name AND the age band under ONE fresh content key
        //    (spec §5.3 encrypt-on-write). All three are sealed at the SAME instant, under the SAME
        //    content key — the audience is guaranteed identical (whoever can recognise the face can
        //    read the name + age; the server, neither). The local model carries no age band today,
        //    so the default `.unknown` is sealed — but the path is uniform: even `.unknown` goes up
        //    as ciphertext, never a plaintext enum. FAIL-LOUD: a seal error throws and aborts the
        //    write before anything is sent; never a plaintext field. This is the ONLY place a fresh
        //    content key is minted, and ONLY for a person with no vault wrap AND no server embeddings
        //    (R-RE1 — a re-enrolment NEVER reaches here; it took the reuse branch above).
        let displayName = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sealed = try crypto.sealEnrolment(
            templates: templates,
            displayName: displayName.isEmpty ? person.name : displayName,
            ageBand: .unknown)

        // §4.6 / ADR-0007: zero the in-memory plaintext templates the INSTANT they are sealed —
        // UNCONDITIONALLY, on every exit path. The remaining steps (held-group-key fetch, group
        // wrap, the enrol RPC) can each throw; this `defer` guarantees the plaintext is wiped even
        // when one of them fails, closing the window where a thrown error after sealing but before
        // the wipe would leave raw biometrics lingering in RAM. The templates are never read again
        // after sealing (the sealed ciphertexts carry forward), so wiping them here is safe.
        defer {
            for i in templates.indices { templates[i].resetBytes(in: 0..<templates[i].count) }
            // Verification seam (test-only; nil in production): hand back the now-zeroed buffers so
            // a test can prove the wipe happened before they are dropped — on success AND on a
            // thrown error from any of the steps below.
            onTemplatesZeroed?(templates)
            templates.removeAll(keepingCapacity: false)
        }

        // 3. Fetch the held home-Click group-key version FIRST — the group wrap must be sealed under
        //    a key the account actually holds, or the roster row would be undecryptable by anyone.
        //    FAIL LOUD before sending anything if the account holds no key for the home Click: a
        //    missing key leaves nothing written (the read returns nothing; no write was attempted).
        guard let groupKeyVersion = try await crypto.heldGroupKeyVersion(forClick: clickID) else {
            throw NoHeldGroupKeyError(clickID: clickID)
        }

        // 4. Compute the `.group` content-key wrap BYTES locally (the SAME content key, re-wrapped
        //    under the held group key) so it travels in the single enrol RPC. A vault-wrap that
        //    won't open throws here — still before any write. "One embedding, many locks" (§6.3):
        //    the vault wrap and this group wrap open the SAME content key; it is never re-minted.
        let groupWrappedContentKey = try crypto.groupWrapContentKey(
            vaultWrappedContentKey: sealed.wrappedContentKey,
            groupKeyVersion: groupKeyVersion)

        // 5. The embeddings as the RPC's jsonb array of sealed ciphertexts (one per slot), base64.
        let embeddings: [EnrolEmbedding] = sealed.templateCiphertexts.enumerated().map { index, ciphertext in
            EnrolEmbedding(templateIndex: index, ciphertextBase64: ciphertext.base64EncodedString())
        }

        // ============================ ONE TRANSACTIONAL WRITE =================================
        // The single `enrol_person` RPC: person + the caller's primary guardianship + every
        // embedding + the vault wrap + an APPROVED opt-in + the group wrap, ALL in one Postgres
        // transaction (all-or-nothing). The display name AND the age band cross as BASE64
        // CIPHERTEXT, the content key only as the two wraps — the server never sees a readable
        // name, age, template, or key. Idempotent on the client-owned id, so a retry finishes the
        // SAME person; the returned id always equals personID. FAIL LOUD: any error propagates and
        // (by the actor's contract) the caller writes NO local roster entry — no half-state.
        let serverID = try await enrolApi.enrolPerson(
            id: personID,
            displayNameCiphertextBase64: sealed.displayNameCiphertext.base64EncodedString(),
            ageBandCiphertextBase64: sealed.ageBandCiphertext.base64EncodedString(),
            isSelf: false,
            clickID: clickID,
            groupKeyVersionID: groupKeyVersion.versionID,
            embeddings: embeddings,
            vaultWrappedContentKeyBase64: sealed.wrappedContentKey.base64EncodedString(),
            groupWrappedContentKeyBase64: groupWrappedContentKey.base64EncodedString(),
            modelVersion: modelVersion)

        // Mark written only AFTER the single transaction succeeded — a failure leaves the person
        // unmarked so the next auto-save retries cleanly. The retry is safe to resume: enrol_person
        // is idempotent on personID, so a retry finishes the SAME person (no duplicate, no orphan —
        // the whole write committed atomically or not at all).
        writtenPersonIDs.insert(personID)
        return Result(serverPersonID: serverID, newlyWritten: true)
    }

    /// Sync a person's display name to the backend via `update_person`, so the chosen name reaches
    /// the server and every OTHER account (an admin viewing the opted-in child, the recognition
    /// roster) — not just the guardian's local roster.
    ///
    /// Why this is separate from `write`: `write` is fire-once per session and stamps the name only
    /// on the FIRST save (`create_person`). A name edited on the review screen, or renamed later in
    /// the People list, never re-runs `create_person`, so without this call the server keeps the
    /// default mint name. `update_person` is idempotent (an unchanged name is a harmless no-op) and
    /// is safe to call on every auto-save / rename — so a name edited AFTER the fire-once `write`
    /// still lands on the next save.
    ///
    /// The name is trimmed; an empty trimmed name is skipped (nothing to sync — never push a blank
    /// over a good server name). Privacy: only the personID is logged, never the name bytes.
    ///
    /// E2EE at rest (migration 0020): the name is SEALED under the person's content key before it
    /// leaves the device, and `update_person` receives base64 ciphertext, never a plaintext name.
    /// The content key is recovered from the account's home (family) Click roster (the same recover
    /// path `resyncBiometrics` uses) — a rename happens long after enrolment, when no content key
    /// is in hand, so it is recovered, the name re-sealed under it, and the ciphertext sent. This
    /// doubles as the lazy-migration backfill write (spec §5.5): a legacy plaintext row is converted
    /// to ciphertext the first time its owner renames or this runs on a load.
    ///
    /// Fail-soft, NOT fail-silent: a network/RPC/crypto hiccup here must not crash or block
    /// enrolment (the local name is already preserved), so the error is caught — but it is LOGGED
    /// privately (CLAUDE.md "no silent fallbacks"), and the next auto-save / rename retries it. This
    /// is deliberately gentler than `write`'s fail-loud alert: a missed name sync is cosmetic and
    /// self-healing, not a lost biometric. Crucially, a SEAL failure is also caught-and-logged and
    /// the write is skipped — it is NEVER a fall-back to sending a plaintext name (spec §5.6: never
    /// a plaintext fallback). No home Click means there is no roster to recover the content key
    /// from, so the sync is skipped (the same honest "not opted in yet" state the write path skips).
    func syncDisplayName(personID: UUID, displayName: String, accountID: UUID) async {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let clickID = homeClick.homeClickID(forAccount: accountID) else { return }
        do {
            // Seal under the person's existing content key (recovered from the Click roster), then
            // send ciphertext. A seal failure throws here and is caught below — never a plaintext send.
            let ciphertext = try await crypto.sealDisplayName(trimmed, forOwnedPerson: personID, inClick: clickID)
            try await personApi.updateDisplayName(
                personID: personID, displayNameCiphertextBase64: ciphertext.base64EncodedString())
        } catch {
            // Don't crash or block — the local name is preserved and the next save retries. But
            // don't swallow it silently: log privately (no name bytes — only the id and the error).
            // A plaintext name is NEVER sent on a seal failure (fail-closed-on-write, not a fallback).
            AuthDiagnostics.log.error(
                "display-name sync failed for person \(personID, privacy: .public): \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Re-sync a person's CURRENT biometric template set to the backend after their looks change (a
    /// look added / removed / re-captured) — replacing the server embeddings in place so the camera
    /// (which matches against the SERVER roster) and every other account use the new looks.
    ///
    /// Why this is separate from `write`: `write` is fire-once per session and seals the templates
    /// only on the FIRST save. A look added or re-captured later never re-runs that seal, so without
    /// this call the server keeps the original set and the new look is local-only — invisible to
    /// recognition (the same class of gap as the rename one `syncDisplayName` closes, for biometrics).
    ///
    /// Respecting the fire-once intent: `write` stays fire-once (it never re-mints a content key on a
    /// repeated auto-save). This re-sync is the complementary path for a GENUINE change — it does not
    /// fire on every auto-save (the caller invokes it only at a real look mutation), and it re-seals
    /// under the SAME content key, recovered from the Click roster, so the existing vault and group
    /// wraps keep opening the new ciphertexts (never re-minted, never re-wrapped). It deliberately
    /// does NOT gate on the in-process `writtenPersonIDs` set: a look changed on a person enrolled in
    /// an EARLIER launch must still re-sync, and that set is empty after a relaunch. The authoritative
    /// "is this person on the backend?" answer is the server itself — if the content key cannot be
    /// recovered (the person was never written to the backend), the re-sync fails soft and is logged,
    /// which is the honest "nothing on the server to replace yet" signal, not a swallowed failure
    /// (the eventual first `write` will carry the current set).
    ///
    /// On a genuine change for an on-backend person: re-seal the current set under the recovered
    /// content key and replace the server embeddings via `reenroll_person` (clear the stale slots) +
    /// `store_embedding` (write the fresh set).
    ///
    /// The plaintext template blobs are ZEROED in place after sealing (§4.6 — raw biometrics must
    /// not linger), unconditionally, on every exit path.
    ///
    /// Fail-SOFT, NOT fail-silent (mirrors `syncDisplayName`): a network/RPC/crypto hiccup must not
    /// crash or block enrolment — the local set is already preserved and the next change retries — so
    /// the error is caught, but it is LOGGED privately (CLAUDE.md "no silent fallbacks"). A missed
    /// re-sync is self-healing (the next look-change retries it), not a lost biometric. Only the
    /// personID is logged, never any template bytes.
    func resyncBiometrics(person: EnrolledPerson, accountID: UUID, modelVersion: String) async {
        let personID = person.id

        // The Click the person was opted into at `write` (their home (family) Click) — the roster the
        // content key is recovered from. No home Click means the person was never opted in, so there
        // is nothing to re-sync against; skip (the normal write path fails loud on this case).
        guard let clickID = homeClick.homeClickID(forAccount: accountID) else { return }

        // Convert the current per-pose embeddings to the crypto core's [Data] form, held in a `var`
        // so the plaintext can be zeroed in place after sealing (§4.6 — raw biometrics must not linger).
        var templates: [Data] = person.embeddings.map(\.blob)
        defer {
            for i in templates.indices { templates[i].resetBytes(in: 0..<templates[i].count) }
            templates.removeAll(keepingCapacity: false)
        }

        do {
            // Re-seal the current set under the SAME content key (recovered from the Click roster)
            // and replace the server embeddings. The clear (reenroll_person) is handed to the core
            // as a closure so it runs in the correct window — AFTER the content-key recovery (which
            // reads the still-present embedding rows) but BEFORE the fresh ciphertexts are written.
            // reenroll_person deletes only embedding rows, never the content-key wraps, so the
            // recovered content key (and the wraps that open it) survive the clear.
            try await crypto.resyncOwnedPerson(
                personID: personID,
                inClick: clickID,
                templates: templates,
                modelVersion: modelVersion,
                clearStaleSlots: { try await personApi.reenroll(personID: personID) })
        } catch {
            // Don't crash or block — the local set is preserved and the next look-change retries. But
            // don't swallow it silently: log privately (no template bytes — only the id and the error).
            AuthDiagnostics.log.error(
                "biometric re-sync failed for person \(personID, privacy: .public): \(error.localizedDescription, privacy: .private)")
        }
    }

    // MARK: - repairClickEnrolment — heal an ALREADY-broken Click's content-key wrap (#496 part F, DEBUG)

    #if DEBUG
    /// The outcome of a repair pass over one Click: per-person, what happened. DEBUG-only.
    struct RepairOutcome: Equatable {
        var repaired: [UUID] = []     // persons whose `.group` wrap was re-sealed under the current key
        var skipped: [UUID] = []      // persons not opted into the target Click (nothing to repair)
        var failed: [UUID] = []       // persons whose recover/wrap threw (logged; the pass continues)
    }

    /// DEBUG-ONLY (#496 part F): heal an ALREADY-broken Click — re-seal each of the account's biometrically-
    /// opted-in persons' `content_key_wrap` for `targetClickID` under the Click's CURRENT group-key version,
    /// using the CORRECTED recover+wrap pair (the adversary's correction):
    ///
    ///   1. `recoverOwnedContentKey(personID:, fromFamilyClick: homeClickID)` — already vault-first / #472-
    ///      hardened; returns the canonical content key (NEVER re-minted).
    ///   2. `wrapRecoveredContentKey(personID:, contentKey:, intoGroupKeyVersion:)` — upserts the `.group`
    ///      wrap idempotently under the target Click's held version.
    ///
    /// This is the manual heal for devices that were already orphaned by the #496 defect BEFORE the structural
    /// fix landed (the structural fix prevents NEW orphans; this repairs OLD ones). It does NOT use
    /// `optInOwnedPerson` (that takes vault-wrap BYTES, not a recovered key — the adversary's correction).
    ///
    /// Targets one Click (e.g. MostertVille, 844b0f51) by iterating the account's OWN persons
    /// (`fetch_my_persons`, guardianship-gated). FAIL-SOFT per person (one failure is logged and the pass
    /// continues); throws only for a precondition that makes the whole pass impossible (no home Click, no held
    /// group key for the target Click). Privacy: logs ids + counts only, never key/template bytes.
    @discardableResult
    func repairClickEnrolment(targetClickID: UUID, accountID: UUID) async throws -> RepairOutcome {
        guard let homeClickID = homeClick.homeClickID(forAccount: accountID) else {
            throw NoHomeClickError(accountID: accountID)
        }
        // The current held group-key version for the TARGET Click — what we re-wrap each content key under.
        // FAIL LOUD if the account holds none (it can't re-seal under a key it doesn't hold).
        guard let targetVersion = try await crypto.heldGroupKeyVersion(forClick: targetClickID) else {
            throw NoHeldGroupKeyError(clickID: targetClickID)
        }

        var outcome = RepairOutcome()
        let persons = try await myPersonsApi.fetchMyPersons()
        for person in persons {
            let personID = person.personID
            do {
                // Recover the canonical content key (vault-first, #472-hardened) from the HOME Click. Never
                // re-minted — this is the SAME content key the embeddings are sealed under.
                let contentKey = try await crypto.recoverOwnedContentKey(
                    personID: personID, fromFamilyClick: homeClickID)
                // Re-seal (.group wrap) under the TARGET Click's current version — idempotent upsert.
                try await crypto.wrapRecoveredContentKey(
                    personID: personID, contentKey: contentKey, intoGroupKeyVersion: targetVersion)
                outcome.repaired.append(personID)
            } catch {
                // One person's recover/wrap failure must not stop the others — log privately and continue.
                outcome.failed.append(personID)
                AuthDiagnostics.log.error(
                    "#496 repair failed for person \(personID, privacy: .public) in Click \(targetClickID, privacy: .public): \(error.localizedDescription, privacy: .private)")
            }
        }
        AuthDiagnostics.log.info(
            "#496 repair of Click \(targetClickID, privacy: .public): repaired \(outcome.repaired.count, privacy: .public), failed \(outcome.failed.count, privacy: .public)")
        return outcome
    }
    #endif

    // MARK: - backfillLegacyPersonNames — self-healing legacy person-name backfill (migration 0020)

    /// Self-heal the legacy persons this account OWNS whose stored display name is still UNENCRYPTED
    /// (a pre-name-encryption enrolment: plaintext `person.display_name`, NULL
    /// `display_name_ciphertext`). Such a person shows their name in the Members list (member names
    /// were sealed recently) but a neutral placeholder in "Recognised people" / the approvals queue,
    /// which deliberately show ONLY the decrypted ciphertext name (server-blindness). This re-seals
    /// each such name under the person's EXISTING content key and stores the ciphertext, so the real
    /// name appears everywhere a decrypted name is shown.
    ///
    /// **Inherently per-owner — this can ONLY heal the CURRENT account's own persons.** Re-sealing a
    /// name needs the person's CONTENT key, which only the owner can recover (from their Click roster
    /// wraps). `fetch_my_persons` is guardianship-gated server-side, so the enumerated set IS exactly
    /// the account's own persons — there is no way to attempt (or even see) another account's person.
    /// A shared person ("Lauren") whose name is unencrypted on Carl's view heals when LAUREN's device
    /// runs this, not Carl's.
    ///
    /// **Reuses the rename seam, no new crypto.** Each per-person heal is the exact `syncDisplayName`
    /// path the rename / lazy-migration-backfill write already uses (recover content key from the
    /// account's home Click roster → `sealDisplayName` → `update_person` as base64 ciphertext). A
    /// plaintext name is NEVER sent or logged.
    ///
    /// **Detection is the server's truth.** A person is healed only when the server says
    /// `nameNeedsBackfill == true` (its display name ciphertext IS NULL). An already-encrypted person
    /// is skipped — so the pass is idempotent and a second launch re-seals nothing.
    ///
    /// **Fail-SOFT per person** (mirrors `syncDisplayName`): one person's seal/RPC/lookup failure is
    /// caught-and-logged inside `syncDisplayName` and never aborts the rest; an empty enumeration or a
    /// failed `fetch_my_persons` simply returns (the next launch retries). Designed to run in the
    /// BACKGROUND off launch — it never throws, never crashes, never blocks the UI. A person with no
    /// local plaintext name to seal (e.g. enrolled on another device, not in this device's roster) is
    /// skipped — there is nothing on THIS device to re-seal, and we never invent a name.
    ///
    /// - Parameters:
    ///   - accountID: the signed-in account (whose home Click roster the content key is recovered from).
    ///   - localName: the device's plaintext name for a person id, or `nil` when this device has none.
    ///     Defaults to the on-disk `RosterStore` (the local source of truth for owned persons' names).
    func backfillLegacyPersonNames(
        accountID: UUID,
        localName: @Sendable (UUID) -> String? = { id in
            RosterStore.production().all().first(where: { $0.id == id })?.name
        }
    ) async {
        // Enumerate the account's OWN persons (guardianship-gated). A transport failure here is not
        // fatal — the backfill is self-healing, so it simply waits for the next launch.
        let persons: [MyPersonRow]
        do {
            persons = try await myPersonsApi.fetchMyPersons()
        } catch {
            AuthDiagnostics.log.error(
                "person-name backfill: couldn't enumerate owned persons: \(error.localizedDescription, privacy: .private)")
            return
        }

        for person in persons where person.nameNeedsBackfill {
            // Only this device's local plaintext name can seed the heal — the server never returns the
            // legacy plaintext (server-blindness). No local name → nothing to re-seal on THIS device; skip.
            guard let name = localName(person.personID) else { continue }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Reuse the rename seam: recover the content key from the home Click roster, seal the name
            // under it, store the ciphertext. Fail-soft per person (caught + logged inside); never a
            // plaintext send. One failure does not stop the others.
            await syncDisplayName(personID: person.personID, displayName: trimmed, accountID: accountID)
        }
    }
}
