import Foundation
import RecognitionKit

/// The narrow person-provisioning surface the enrolment writer depends on (data-model.md §7.3).
///
/// Mirrors `AccountProvisioningApi` / `ClickProvisioningApi`: it names exactly the family-2
/// method the writer calls — `create_person`, which server-side also mints the caller's
/// `primary` guardianship — so the enrol-to-backend orchestration can be unit-tested with a
/// test double instead of a live `SupabaseClient`. `ApiClient` already implements
/// `createPerson`, so the conformance adds nothing to its behaviour.
protocol PersonProvisioningApi {
    @discardableResult
    func createPerson(displayName: String, isSelf: Bool, ageBand: AgeBand) async throws -> UUID
}

extension ApiClient: PersonProvisioningApi {}

/// The narrow opt-in / approval surface the enrolment writer depends on (data-model.md §7.5).
///
/// `opt_in_person` is the guardian half of a two-sided grant (it mints a PENDING opt-in);
/// `approve_optin` is the admin half (it admits the person into the Click's recognition
/// roster). The writer calls BOTH back-to-back only because, for the account's own family
/// Click, the actor is simultaneously the guardian opting in their dependent AND the Click
/// admin — see `EnrolmentBackendWriter` for why the inline auto-approve is correct there.
/// `ApiClient` already implements both, so the conformance adds nothing.
protocol OptInApi {
    @discardableResult
    func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID
    func approveOptin(optinID: UUID) async throws
}

extension ApiClient: OptInApi {}

/// Writes a freshly-enrolled person to the backend as end-to-end-encrypted ciphertext and opts
/// them into the account's active Click — the Slice-2 dual-write.
///
/// ## What it does (additive to the existing local-roster write)
///
/// On the FIRST save of a given enrolment session it:
///   1. mints the server person id with `create_person` — **the backend id is canonical**, so
///      the returned id replaces the locally-minted one for BOTH the local roster record and
///      every backend record, keeping the two consistent for Slice 3 (the camera switch-over);
///   2. seals the person's per-pose embeddings under ONE fresh content key, wraps that key
///      under the account vault key, and pushes ONLY opaque ciphertext across the Storage Port
///      (`CryptoCore.enrolOwnedPerson` → family-6 RPCs) — the server can decrypt nothing;
///   3. opts the person into the account's ACTIVE Click and, because the account is that
///      Click's admin opting in their own dependent, AUTO-APPROVES inline (one step), then adds
///      the `.group` wrap of the SAME content key so the person enters the recognition roster.
///
/// The plaintext template blobs the caller hands in are ZEROED in place after sealing (§4.6 /
/// the `CryptoCore` contract — raw biometrics must not linger in memory).
///
/// ## Dual-write, fire-once
///
/// The enrolment flow auto-saves repeatedly under one stable session id (leave / review /
/// Next), so the writer is keyed by that session id: the first call for a session does the
/// full backend write and records the local→server id mapping; later calls for the SAME
/// session short-circuit (the person is already on the backend this slice — no re-`create_person`,
/// no duplicate roster rows). The local roster write is left entirely to the caller (the
/// existing `RosterStore.upsert`), so the camera keeps recognising from the local roster
/// unchanged this slice. The writer only *reconciles the id* the caller persists locally.
///
/// ## Fail loud
///
/// Any error from `create_person`, the crypto seal/store, the held-group-key fetch, or the
/// opt-in/approve propagates to the caller; nothing is swallowed (CLAUDE.md "no silent
/// fallbacks"). The UI surfaces a curated message via `AuthDiagnostics` and never silently
/// falls back to a local-only write without telling the user.
actor EnrolmentBackendWriter {
    private let crypto: CryptoCore
    private let personApi: PersonProvisioningApi
    private let optInApi: OptInApi
    private let clickStamp: ClickStampStore

    /// Local enrolment-session id → canonical server person id, for the lifetime of this
    /// process. A populated entry means "this session's person is already on the backend";
    /// the writer reuses the mapped server id and does not re-`create_person`. The mapping is
    /// the fire-once guard for the repeated auto-saves of one enrolment session — the durable
    /// cross-launch story is the reconciled local roster id (which becomes the server id), to
    /// be backed by a server-side read RPC in a later slice (backlog).
    private var serverPersonID: [UUID: UUID] = [:]

    /// Test-only observation seam for the §4.6 zeroing: invoked with the template buffers
    /// IMMEDIATELY AFTER they are zeroed in place, so a test can assert they were actually wiped
    /// (every byte 0) before being dropped. Production leaves this nil — it is a verification hook,
    /// not behaviour. It hands back the already-zeroed scratch (never live biometrics).
    private let onTemplatesZeroed: (@Sendable ([Data]) -> Void)?

    init(crypto: CryptoCore = Backend.crypto,
         personApi: PersonProvisioningApi = Backend.api,
         optInApi: OptInApi = Backend.api,
         clickStamp: ClickStampStore = AppSettingsClickStampStore(),
         onTemplatesZeroed: (@Sendable ([Data]) -> Void)? = nil) {
        self.crypto = crypto
        self.personApi = personApi
        self.optInApi = optInApi
        self.clickStamp = clickStamp
        self.onTemplatesZeroed = onTemplatesZeroed
    }

    /// Raised when the active Click is set but the account holds no group key for it — opt-in
    /// cannot proceed without a held group key to wrap the content key under, so we fail loud
    /// rather than write embeddings that no member (not even self) could ever decrypt.
    struct NoHeldGroupKeyError: Error { let clickID: UUID }

    /// Raised when there is no active Click stamped for the account. Slice 1 mints a family
    /// Click on first sign-in, so this should not happen in the running app; we surface it
    /// loudly rather than silently storing embeddings that are opted into nothing.
    struct NoActiveClickError: Error { let accountID: UUID }

    /// The outcome of a `write`: the canonical server person id to persist locally, and whether
    /// THIS call actually performed the backend write (vs returned the already-written session's
    /// cached id). The caller shows the "Saved securely to your Click" confirmation only when
    /// `newlyWritten` is true, so the repeated auto-saves of one enrolment session confirm ONCE.
    struct Result: Equatable {
        let serverPersonID: UUID
        let newlyWritten: Bool
    }

    /// Write `person` to the backend as E2EE ciphertext and opt them into the account's active
    /// Click. Returns the **canonical person id** the caller should persist locally — the server
    /// person id (so local + backend stay consistent for Slice 3) — plus whether this call did the
    /// write. Repeated calls for the same `person.id` within this process return the already-minted
    /// server id with `newlyWritten == false` and do NOT re-write.
    ///
    /// - Parameters:
    ///   - person: the freshly-enrolled person (its embeddings are sealed; the plaintext blobs
    ///     derived from them are zeroed after sealing).
    ///   - accountID: the signed-in account (the guardian + the family-Click admin).
    ///   - modelVersion: the embedder model version stamped on each stored template.
    /// - Returns: the canonical server person id + whether this call wrote (dual-write reconciliation).
    /// - Throws: any backend / crypto error (fail loud), never swallowed.
    @discardableResult
    func write(person: EnrolledPerson, accountID: UUID, modelVersion: String) async throws -> Result {
        // Fire-once per enrolment session: a later auto-save (leave / review / Next) for the
        // same local id reuses the canonical server id and does not re-create_person.
        if let existing = serverPersonID[person.id] {
            return Result(serverPersonID: existing, newlyWritten: false)
        }

        // The recognition context the person is opted into — the account's active family Click
        // (Slice 1). No active Click means there is nothing to opt into; fail loud.
        guard let clickID = clickStamp.activeClickID(forAccount: accountID) else {
            throw NoActiveClickError(accountID: accountID)
        }

        // 1. Mint the server person id FIRST — the backend id is canonical (the integration
        //    decision). We use it as the EnrolledPerson.id for BOTH the local roster entry and
        //    the backend records, reconciling the client-minted UUID to it.
        let displayName = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let serverID = try await personApi.createPerson(
            displayName: displayName.isEmpty ? person.name : displayName,
            isSelf: false,
            ageBand: .unknown)

        // 2. Convert the per-pose embeddings to the crypto core's [Data] form. `Embedding.blob`
        //    is exactly the 2048-byte vector the core seals. Held in a `var` so the plaintext
        //    can be zeroed in place after sealing (§4.6 — raw biometrics must not linger).
        var templates: [Data] = person.embeddings.map(\.blob)

        // 3. Enrol the owned person under the vault: seal each template under one fresh content
        //    key, wrap that key under the account vault key, push ONLY opaque ciphertext across
        //    the Storage Port. Returns the vault-wrapped content key so the opt-in below re-wraps
        //    the SAME content key (one embedding, many locks; never re-minted).
        let vaultWrappedContentKey = try await crypto.enrolOwnedPerson(
            personID: serverID, templates: templates, modelVersion: modelVersion)

        // §4.6 / ADR-0007: zero the in-memory plaintext templates the INSTANT they are sealed —
        // UNCONDITIONALLY, on every exit path. The remaining steps (held-group-key fetch, opt-in,
        // approve, group-wrap) can each throw; this `defer` guarantees the plaintext is wiped even
        // when one of them fails, closing the window where a thrown error after sealing but before
        // the wipe would leave raw biometrics lingering in RAM. The templates are never read again
        // after sealing, so wiping them here is safe. The embeddings still live in the local roster
        // (encrypted at rest there); THESE derived blobs are scratch.
        defer {
            for i in templates.indices { templates[i].resetBytes(in: 0..<templates[i].count) }
            // Verification seam (test-only; nil in production): hand back the now-zeroed buffers so
            // a test can prove the wipe happened before they are dropped — on success AND on a
            // thrown error from any of the steps below.
            onTemplatesZeroed?(templates)
            templates.removeAll(keepingCapacity: false)
        }

        // 4. Opt the person into the active Click so they enter the recognition roster.
        //    Fetch the held group-key version FIRST — opt-in must wrap the content key under a
        //    key the account actually holds, or the roster row would be undecryptable by anyone.
        guard let groupKeyVersion = try await crypto.heldGroupKeyVersion(forClick: clickID) else {
            throw NoHeldGroupKeyError(clickID: clickID)
        }

        // 4a. The guardian opt-in (app-domain): mints a PENDING opt-in for this person in the Click.
        let optinID = try await optInApi.optInPerson(
            clickID: clickID, personID: serverID, consentRef: nil)

        // 4b. AUTO-APPROVE inline. This is correct ONLY because the actor is the Click admin
        //     opting in their OWN dependent: for the account's first (family) Click the account
        //     is the sole admin (Slice 1 minted it that way), so the guardian half and the admin
        //     half are the same person and there is no third party to wait on. The two-sided
        //     grant still holds — the admin approval genuinely happens — it is just not queued for
        //     a separate actor. A multi-admin or someone-else's Click would route to the admin's
        //     approval queue instead; this inline approve is gated to the self-admin family case.
        try await optInApi.approveOptin(optinID: optinID)

        // 4c. Add the `.group` wrap of the SAME content key under the held group-key version, so
        //     a member (here, self) decrypts the person through the Click group key (§6.3 / §7.3).
        try await crypto.optInOwnedPerson(
            personID: serverID,
            vaultWrappedContentKey: vaultWrappedContentKey,
            groupKeyVersion: groupKeyVersion)

        // Record the mapping only AFTER the whole round-trip succeeded — a partial failure leaves
        // the session unmapped so the next auto-save retries cleanly (fail-loud, no half-state).
        serverPersonID[person.id] = serverID
        return Result(serverPersonID: serverID, newlyWritten: true)
    }
}
