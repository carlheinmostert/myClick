import Foundation
import Supabase

/// The typed gateway to the backend's RPC door.
///
/// Every method wraps exactly one `SECURITY DEFINER` RPC (data-model.md §7) via
/// `supabase.rpc(name, params:)`. The client **never** touches a table directly — the
/// schema is deny-all, so the RPCs are the only way in (CLAUDE.md "no direct DB
/// access"; data-model.md §2). This mirrors homefit's `api_client` pattern: one
/// enumerated method per RPC, Codable request/response types, no ad-hoc query building.
///
/// Authorisation is carried implicitly: the shared client's session sets `auth.uid()`,
/// which the RPCs resolve to the calling account and gate on (`is_guardian`, `is_admin`,
/// `is_member`, …). So app-domain calls do not pass the caller's own account id.
///
/// **Coverage note (2d):** this wraps the *core* flows — account lifecycle, person /
/// enrolment, click + invite/join, capture propose/accept, opt-in + approve, and the
/// family-6 key-distribution storage port. The remaining RPCs (full premises CRUD,
/// licences/billing, the approvals/audit family, co-guardian propose/accept, handover,
/// rotation, `put_content_key_wraps`, `fetch_account_pubkey`) are marked
/// `TODO(2d-follow-up)` below and listed in the phase report. They are mechanical
/// additions following the exact same pattern.
final class ApiClient {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    // MARK: - Family 1: Account and identity (data-model.md §7.2)

    /// Mint (or no-op return) the caller's account plus its `free_personal` licence.
    /// Idempotent — the explicit provisioning step after first magic-link sign-in.
    /// Returns the account id (= `auth.uid()`).
    @discardableResult
    func createAccount(authRef: String, identityPubkeyBase64: String? = nil) async throws -> UUID {
        try await callReturning(
            "create_account",
            params: CreateAccountParams(authRef: authRef, identityPubkeyBase64: identityPubkeyBase64)
        )
    }

    /// Register or replace the Secure Enclave public key on a new device.
    func publishIdentityKey(pubkeyBase64: String) async throws {
        try await callVoid("publish_identity_key", params: PublishIdentityKeyParams(pubkeyBase64: pubkeyBase64))
    }

    /// Soft-delete the caller's account (30-day grace, then hard delete). Self-scoped;
    /// no params.
    func closeAccount() async throws {
        try await callVoidNoParams("close_account")
    }

    // MARK: - Family 2: Person and enrolment (data-model.md §7.3)

    /// Mint a person plus the caller's `primary` guardianship. Returns the person id.
    @discardableResult
    func createPerson(displayName: String, isSelf: Bool = false, ageBand: AgeBand = .unknown) async throws -> UUID {
        try await callReturning(
            "create_person",
            params: CreatePersonParams(displayName: displayName, isSelf: isSelf, ageBand: ageBand)
        )
    }

    /// Supersede a person's stale templates so fresh ones can be stored (family 6).
    /// Guardian-gated.
    func reenrollPerson(personID: UUID) async throws {
        try await callVoid("reenroll_person", params: ReenrollPersonParams(personID: personID))
    }

    // MARK: - Family 3: Click and membership (data-model.md §7.4)

    /// Mint a Click, the creator's admin membership, and the first group-key version.
    /// Returns the Click id.
    @discardableResult
    func createClick(name: String, category: ClickCategory) async throws -> UUID {
        try await callReturning("create_click", params: CreateClickParams(name: name, category: category))
    }

    /// Return an invite token for a Click (admin-gated). `expiry` nil → server default
    /// (now + 7 days).
    @discardableResult
    func createInvite(clickID: UUID, expiry: Date? = nil) async throws -> String {
        try await callReturning("create_invite", params: CreateInviteParams(clickID: clickID, expiry: expiry))
    }

    /// Join a Click by invite token. Returns the (possibly pre-existing) membership id.
    @discardableResult
    func joinClick(inviteToken: String) async throws -> UUID {
        try await callReturning("join_click", params: JoinClickParams(inviteToken: inviteToken))
    }

    /// Propose the photographer (capture) role to a member — the billing moment.
    /// Admin-gated; optionally bundles a licence seat. Half of a two-sided grant.
    func proposeCapture(clickID: UUID, accountID: UUID, licenceOffer: UUID? = nil) async throws {
        try await callVoid(
            "propose_capture",
            params: ProposeCaptureParams(clickID: clickID, accountID: accountID, licenceOffer: licenceOffer)
        )
    }

    /// Accept the photographer role for oneself. Flips `can_capture` on only if the
    /// caller holds an applicable licence (the capture-licence rule). The accept half.
    func acceptCapture(clickID: UUID) async throws {
        try await callVoid("accept_capture", params: AcceptCaptureParams(clickID: clickID))
    }

    // MARK: - Family 4: Opt-in and roster (data-model.md §7.5)

    /// A guardian opts a child into a Click (pending). Guardian-gated. Returns the
    /// opt-in id. Half of a two-sided grant.
    @discardableResult
    func optInPerson(clickID: UUID, personID: UUID, consentRef: String? = nil) async throws -> UUID {
        try await callReturning(
            "opt_in_person",
            params: OptInPersonParams(clickID: clickID, personID: personID, consentRef: consentRef)
        )
    }

    /// Admin approves an opt-in; the person enters the Click's recognition roster.
    /// The accept half.
    func approveOptin(optinID: UUID) async throws {
        try await callVoid("approve_optin", params: ApproveOptinParams(optinID: optinID))
    }

    // MARK: - Family 6: Key distribution — the Storage Port [P] (data-model.md §7.7)

    /// Store one encrypted face template (opaque base64). Guardian-gated; upserts the
    /// (person, template_index) slot so re-enrolment replaces in place. Returns the row id.
    @discardableResult
    func storeEmbedding(
        personID: UUID,
        templateIndex: Int,
        ciphertextBase64: String,
        modelVersion: String
    ) async throws -> UUID {
        try await callReturning(
            "store_embedding",
            params: StoreEmbeddingParams(
                personID: personID,
                templateIndex: templateIndex,
                ciphertextBase64: ciphertextBase64,
                modelVersion: modelVersion
            )
        )
    }

    /// Distribute a group-key version to members on admit (admin-gated). Each wrap is
    /// the group key sealed under one member's identity public key, base64. Returns the
    /// group-key-version id.
    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [MemberWrap]) async throws -> UUID {
        try await callReturning(
            "distribute_group_key",
            params: DistributeGroupKeyParams(clickID: clickID, version: version, memberWraps: memberWraps)
        )
    }

    /// Fetch the caller's group-key wraps for a Click (member-gated). Opaque base64 —
    /// the Secure Enclave unwraps them. A table-returning RPC.
    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapRow] {
        try await callTable("fetch_my_group_key_wraps", params: FetchClickParams(clickID: clickID))
    }

    /// Fetch a Click's roster ciphertext for on-device recognition (member-gated).
    /// Opaque base64 per (person, template). A table-returning RPC.
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextRow] {
        try await callTable("fetch_roster_ciphertext", params: FetchClickParams(clickID: clickID))
    }

    // MARK: - TODO(2d-follow-up): remaining RPCs (mechanical, same pattern)
    //
    // Family 1: publish_identity_key (done), export_my_data() -> jsonb
    // Family 2: propose_guardian/accept_guardian [2], update_person, handover_person [2],
    //           set_biometric_pause
    // Family 3: update_click, set_admin, leave_click, remove_member, archive_click,
    //           delete_click
    // Family 4: reject_optin, opt_out_person, event_exclude_person
    // Family 5 (premises): add_premises, add_event_premises, extend_event,
    //           update_premises, delete_premises
    // Family 6: put_content_key_wraps, rotate_group_key, fetch_account_pubkey
    // Family 7 (licences/billing): per 0010
    // Family 8 (approvals/audit): per 0011 (note: audit is server-side; no client append)

    // MARK: - RPC plumbing

    /// Call an RPC that returns a scalar value (uuid / text), decoding it.
    private func callReturning<P: Encodable & Sendable, R: Decodable & Sendable>(
        _ name: String,
        params: P
    ) async throws -> R {
        try await client.rpc(name, params: params).execute().value
    }

    /// Call an RPC that returns `void`. We `.execute()` and discard the (empty) result.
    private func callVoid<P: Encodable & Sendable>(_ name: String, params: P) async throws {
        try await client.rpc(name, params: params).execute()
    }

    /// Call a no-parameter RPC that returns `void`.
    private func callVoidNoParams(_ name: String) async throws {
        try await client.rpc(name).execute()
    }

    /// Call a table-returning RPC, decoding the rows into `[R]`.
    private func callTable<P: Encodable & Sendable, R: Decodable & Sendable>(
        _ name: String,
        params: P
    ) async throws -> [R] {
        try await client.rpc(name, params: params).execute().value
    }
}
