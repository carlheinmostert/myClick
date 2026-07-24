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
    ///
    /// #813 — `firstNameCiphertextBase64` / `surnameCiphertextBase64` carry the STRUCTURED name
    /// (migration 0079), sealed under the SAME content key. Both may be `nil` (no structured name; the
    /// surname is optional by design). NB: these are spelled out in the requirement rather than left to
    /// `ApiClient`'s default arguments — a protocol witness must match the FULL parameter list, and default
    /// arguments do NOT satisfy a shorter requirement.
    @discardableResult
    func createPerson(id: UUID,
                      displayNameCiphertextBase64: String,
                      isSelf: Bool,
                      ageBandCiphertextBase64: String?,
                      firstNameCiphertextBase64: String?,
                      surnameCiphertextBase64: String?) async throws -> UUID

    /// Edit an already-registered person's name (the `update_person` RPC, guardian-gated), passing the new
    /// display name AND (#813) the STRUCTURED first name + surname as BASE64 CIPHERTEXT (sealed under the
    /// person's content key). Distinct from `create_person`'s fire-once registration: a rename happens AFTER
    /// the person exists on the backend, so it must be replayable on every save/edit. This is the seam the
    /// enrolment writer's `syncDisplayName` calls; tests record it via a mock conformer.
    ///
    /// #813 — this is also the PROPAGATION seam: the structured pair is written on the FAMILY record, and
    /// because every inheriting Click reads that one person row, the edit reaches them with nothing to sync.
    /// All three ciphertexts go in ONE call (`update_person` takes them together), so a rename can never
    /// half-land. A `nil` structured field means "leave unchanged", never "clear".
    func updateDisplayName(personID: UUID,
                           displayNameCiphertextBase64: String,
                           firstNameCiphertextBase64: String?,
                           surnameCiphertextBase64: String?) async throws

    /// Clear an already-registered person's stale embedding slots ahead of re-storing a fresh
    /// template set (the `reenroll_person` RPC, guardian-gated). Distinct from `create_person`: a
    /// re-enrolment happens AFTER the person exists, when their looks change (a look added /
    /// removed / re-captured), so it must be replayable. This is the seam the enrolment writer's
    /// `resyncBiometrics` calls before re-storing the re-sealed ciphertexts; tests record it.
    func reenroll(personID: UUID) async throws
}

extension ApiClient: PersonProvisioningApi {
    /// Forward the protocol's name edit to the full `update_person` RPC, leaving the age band unchanged
    /// (`nil`). The display name and (#813) the structured pair all cross as base64 ciphertext in ONE call
    /// (migrations 0020 + 0079).
    func updateDisplayName(personID: UUID,
                           displayNameCiphertextBase64: String,
                           firstNameCiphertextBase64: String?,
                           surnameCiphertextBase64: String?) async throws {
        try await updatePerson(personID: personID,
                               displayNameCiphertextBase64: displayNameCiphertextBase64,
                               ageBandCiphertextBase64: nil,
                               firstNameCiphertextBase64: firstNameCiphertextBase64,
                               surnameCiphertextBase64: surnameCiphertextBase64)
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
///
/// #813 — this is also the FAMILY CAPTURE POINT for the structured name (migration 0079): the first name +
/// surname ciphertexts ride the same one-shot commit. The requirement spells them out rather than relying
/// on `ApiClient`'s default arguments — a protocol witness must match the FULL parameter list.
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
        modelVersion: String,
        firstNameCiphertextBase64: String?,
        surnameCiphertextBase64: String?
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

        // ============================ MINT-vs-REUSE on SERVER TRUTH (#496/#507, C1) ============================
        // The load-bearing fix: a re-import / re-enrol / reinstall of an ALREADY-enrolled person must REUSE
        // their existing content key, never re-mint it (ADR-0020). The in-process `writtenPersonIDs` guard
        // above is empty after a relaunch, so it cannot answer "does this person already exist?" — only the
        // SERVER can. If the person already has a server record (a vault wrap OR any readable embedding +
        // group wrap — F3), route through the CK-REUSE path; otherwise mint exactly once for a genuinely-new
        // person. A transport error from the existence check PROPAGATES (fail loud) — we never mint over an
        // existing content key on a failed read.
        if try await crypto.personHasServerRecord(personID: personID, homeClick: clickID) {
            try await reuseExistingPerson(person: person, accountID: accountID, clickID: clickID, modelVersion: modelVersion)
            writtenPersonIDs.insert(personID)
            return Result(serverPersonID: personID, newlyWritten: true)
        }

        // ============================ COMPUTE ALL CRYPTO IN MEMORY ============================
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
        //    write before anything is sent; never a plaintext field.
        //
        // #813 — THIS IS THE FAMILY CAPTURE of the structured name (migration 0079). The first name and
        // surname are sealed here, under that SAME content key, at that SAME instant — so the audience is
        // identical and no new key material appears. Every Click the child later joins INHERITS this one
        // person row; none of them ever re-captures a name. The legacy single-blob display name is the
        // COMBINED "first surname" (`person.fullName`), so a client still reading only the blob shows the
        // whole name exactly as before; the structured pair is what an admin uses to tell five Sallys apart.
        // The surname is optional — `nil`/blank seals nothing and the row simply carries no surname.
        let displayName = person.fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstName = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sealed = try crypto.sealEnrolment(
            templates: templates,
            displayName: displayName.isEmpty ? person.name : displayName,
            ageBand: .unknown,
            firstName: firstName.isEmpty ? person.name : firstName,
            surname: person.surname)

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
            modelVersion: modelVersion,
            // #813 — the structured name, captured at the family (0079). Optional: a person with no surname
            // sends nil, which the RPC stores as "no surname captured" rather than an encrypted empty string.
            firstNameCiphertextBase64: sealed.firstNameCiphertext?.base64EncodedString(),
            surnameCiphertextBase64: sealed.surnameCiphertext?.base64EncodedString())

        // Mark written only AFTER the single transaction succeeded — a failure leaves the person
        // unmarked so the next auto-save retries cleanly. The retry is safe to resume: enrol_person
        // is idempotent on personID, so a retry finishes the SAME person (no duplicate, no orphan —
        // the whole write committed atomically or not at all).
        writtenPersonIDs.insert(personID)
        return Result(serverPersonID: serverID, newlyWritten: true)
    }

    /// Re-import / re-enrol an ALREADY-enrolled person, REUSING their existing content key (#496/#507, C1).
    ///
    /// Reached only from `write` when `crypto.personHasServerRecord` says the person already exists
    /// server-side. The whole point: never re-mint the content key (that would strand peer/school Click
    /// wraps on the old key — the bug). The crypto core refuses an empty template set (F2), recovers the
    /// EXISTING content key vault-first, VALIDATES it opens an existing server embedding (C5 — fail loud on
    /// divergence or on a witness-read failure, nothing written), re-seals the supplied templates + name under
    /// that SAME key, replaces the server embeddings in place via `reenroll_person` (clear) + `store_embedding`
    /// (re-store), and then BEST-EFFORT re-wraps the content key across every Click the owner can key (C4).
    /// The re-sealed name is then synced via `update_person`.
    ///
    /// FAIL LOUD up to and including the re-store: any error from the empty-set guard, the recover/validate,
    /// the clear, or the re-store propagates (the actor's contract leaves no local write on a throw). The
    /// eager heal (step 6) is the ONLY best-effort step — the embeddings are already re-stored under the
    /// unchanged key, so a heal hiccup is pure convergence and is caught + logged inside the core, never a
    /// re-import failure. A `DivergentContentKeyError` means the recovered key did not open the person's
    /// embeddings — the re-import aborts rather than re-keying.
    private func reuseExistingPerson(
        person: EnrolledPerson, accountID: UUID, clickID: UUID, modelVersion: String
    ) async throws {
        let personID = person.id
        // #813 — the legacy blob is the COMBINED name (`fullName`), matching the first-enrol path, so a
        // client reading only the blob still shows the whole name.
        let displayName = person.fullName.trimmingCharacters(in: .whitespacesAndNewlines)

        // Convert embeddings to the crypto core's [Data] form, zeroed in place after re-sealing (§4.6).
        var templates: [Data] = person.embeddings.map(\.blob)
        defer {
            for i in templates.indices { templates[i].resetBytes(in: 0..<templates[i].count) }
            onTemplatesZeroed?(templates)
            templates.removeAll(keepingCapacity: false)
        }

        // Recover the EXISTING content key, validate it opens an existing embedding (C5), re-seal +
        // re-store under it (never re-minted), and eagerly re-wrap it across the owner's Clicks (C4 — the
        // heal lives inside `reuseExistingEnrolment`, which already holds the validated key). The clear runs
        // in the correct window (after recovery, before the re-store) via the closure, as `resyncBiometrics`.
        let reused = try await crypto.reuseExistingEnrolment(
            personID: personID,
            homeClick: clickID,
            templates: templates,
            displayName: displayName.isEmpty ? person.name : displayName,
            ageBand: .unknown,
            modelVersion: modelVersion,
            clearStaleSlots: { try await self.personApi.reenroll(personID: personID) })

        // Sync the re-sealed display name (under the SAME content key) so the refreshed name reaches the
        // server and every other account. The age band is sealed under the same key inside the core; the
        // name is the field a re-import refreshes, mirroring the rename seam (update_person, ciphertext).
        //
        // #813 — the STRUCTURED pair is re-sealed under that SAME (recovered, never re-minted) content key
        // and rides the SAME single `update_person` call, so a re-import refreshes the whole name atomically.
        // Sealed via `sealStructuredName`, which recovers the key once for both fields. A person with no
        // surname seals nothing for it (nil), which the RPC reads as "leave unchanged" — so a re-import can
        // never wipe a surname the family captured, matching the server's coalesce-on-resume rule.
        let reusedStructured = try await crypto.sealStructuredName(
            firstName: person.name,
            surname: person.surname,
            forOwnedPerson: personID,
            inClick: clickID)
        try await personApi.updateDisplayName(
            personID: personID,
            displayNameCiphertextBase64: reused.displayNameCiphertext.base64EncodedString(),
            firstNameCiphertextBase64: reusedStructured.firstNameCiphertext?.base64EncodedString(),
            surnameCiphertextBase64: reusedStructured.surnameCiphertext?.base64EncodedString())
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
    ///
    /// #450 — SURFACE the outcome: this returns a `Result` so a caller that WANTS to react to a failed
    /// sync (e.g. show a "name not yet synced" hint, or drive a retry) can, instead of the outcome being
    /// permanently lost inside the method. The local display name is always authoritative; the server value
    /// may lag briefly, so the return is `@discardableResult` — the fire-and-forget callers (the auto-save /
    /// rename paths) may still ignore it and rely on the next save retrying, exactly as before, and the
    /// error is STILL logged here regardless. A skipped sync (empty name, or no home Click) is `.success` —
    /// there was nothing to send, not a failure. (A durable retry QUEUE — the pending-ops pattern the finding
    /// floats as Option B — is a larger cross-cutting change tracked separately; this hardening makes the
    /// failure observable at the seam without that plumbing.)
    ///
    /// #813 — this is ALSO the structured-name write (migration 0079), and the PROPAGATION seam. `displayName`
    /// is the person's FIRST name (what every caller passes: the local roster's `name`, the inline field's
    /// buffer); `surname` is the optional second half. The legacy single-blob display name is sealed as the
    /// COMBINED "first surname" so a client reading only the blob still shows the whole name, while the
    /// structured pair goes up as two independent ciphertexts. All three ride ONE `update_person` call, so a
    /// rename can never half-land. Because the guardian edits the FAMILY record and every inheriting Click
    /// reads that one person row, this write is what propagates a corrected surname to a school Click — there
    /// is nothing to fan out. `surname` defaults to `nil` so existing call sites compile unchanged; a `nil`
    /// means "leave the stored surname unchanged", never "clear it".
    @discardableResult
    func syncDisplayName(personID: UUID,
                         displayName: String,
                         accountID: UUID,
                         surname: String? = nil) async -> Swift.Result<Void, Error> {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success(()) }
        guard let clickID = homeClick.homeClickID(forAccount: accountID) else { return .success(()) }
        let trimmedSurname = surname?.trimmingCharacters(in: .whitespacesAndNewlines)
        // The legacy blob stays the COMBINED name (back-compat for any reader that only knows the blob).
        let combined = [trimmed, trimmedSurname].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        do {
            // Seal under the person's existing content key (recovered from the Click roster), then
            // send ciphertext. A seal failure throws here and is caught below — never a plaintext send.
            let ciphertext = try await crypto.sealDisplayName(combined, forOwnedPerson: personID, inClick: clickID)
            // #813 — the structured pair, re-sealed under that SAME recovered content key (never re-minted),
            // so every Click that already inherits this person opens the new name with the wrap it holds.
            let structured = try await crypto.sealStructuredName(
                firstName: trimmed, surname: trimmedSurname, forOwnedPerson: personID, inClick: clickID)
            try await personApi.updateDisplayName(
                personID: personID,
                displayNameCiphertextBase64: ciphertext.base64EncodedString(),
                firstNameCiphertextBase64: structured.firstNameCiphertext?.base64EncodedString(),
                surnameCiphertextBase64: structured.surnameCiphertext?.base64EncodedString())
            return .success(())
        } catch {
            // Don't crash or block — the local name is preserved and the next save retries. But
            // don't swallow it silently: log privately (no name bytes — only the id and the error) AND
            // hand the failure back to the caller (#450) so it is no longer permanently discarded here.
            // A plaintext name is NEVER sent on a seal failure (fail-closed-on-write, not a fallback).
            AuthDiagnostics.log.error(
                "display-name sync failed for person \(personID, privacy: .public): \(error.localizedDescription, privacy: .private)")
            return .failure(error)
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
    ///   - localSurname: #813 — the device's plaintext SURNAME for a person id, or `nil`. Defaults to the
    ///     same on-disk `RosterStore`. `nil` is ordinary (the surname is optional), so it never blocks a heal.
    func backfillLegacyPersonNames(
        accountID: UUID,
        // These `@Sendable` defaults mint a fresh `RosterStore.production()` per lookup rather than
        // capturing a (non-Sendable) shared store. That is a pure warm READ and is safe post-DP3: the
        // destructive §4.8 reconcile is no longer a construction side effect (it is launch-scoped on the
        // shared store), so building one here can never crypto-shred an in-flight enrolment sidecar.
        localName: @Sendable (UUID) -> String? = { id in
            RosterStore.production().all().first(where: { $0.id == id })?.name
        },
        localSurname: @Sendable (UUID) -> String? = { id in
            RosterStore.production().all().first(where: { $0.id == id })?.surname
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

        // #813 — heal BOTH legacy gaps in the one pass, since both are re-sealed by the same rename seam
        // under the same recovered content key: a pre-0020 row with no display-name ciphertext, AND a
        // pre-0079 row that has a display name but no STRUCTURED name. Detection stays the server's truth,
        // so the pass is idempotent — a person already carrying both is skipped and nothing is re-sealed.
        // `structuredNameNeedsBackfill` keys on the FIRST name only: a person legitimately without a
        // surname is NOT dragged through a heal on every launch.
        for person in persons where person.nameNeedsBackfill || person.structuredNameNeedsBackfill {
            // Only this device's local plaintext name can seed the heal — the server never returns the
            // legacy plaintext (server-blindness). No local name → nothing to re-seal on THIS device; skip.
            guard let name = localName(person.personID) else { continue }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Reuse the rename seam: recover the content key from the home Click roster, seal the name
            // under it, store the ciphertext. Fail-soft per person (caught + logged inside); never a
            // plaintext send. One failure does not stop the others.
            await syncDisplayName(personID: person.personID,
                                  displayName: trimmed,
                                  accountID: accountID,
                                  surname: localSurname(person.personID))
        }
    }
}
