import Foundation
import os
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
/// **Coverage (complete as of the 2d follow-up):** every `SECURITY DEFINER` RPC across
/// families 1–8 (migrations 0006–0012) is wrapped here — account lifecycle + data
/// export, person / enrolment + guardianship (propose/accept/handover/biometric pause),
/// click + invite/join + governance (update/admin/leave/remove/archive/delete), capture
/// propose/accept, opt-in + approve/reject/opt-out, premises CRUD + event lifecycle, the
/// family-6 key-distribution storage port (store/distribute/fetch + content-key wraps,
/// rotation, account pubkey), licences/billing, and the approvals/audit family. The audit
/// log is append-only server-side; the client only reads it (`fetchAuditLog`) and exports
/// the consent CSV — there is no client-side audit append.
final class ApiClient {
    private let client: SupabaseClient

    private static let log = Logger(subsystem: "backend.myclick", category: "ApiClient")

    init(client: SupabaseClient) {
        self.client = client
    }

    // MARK: - Family 0: The world (PROTOCOL.md §2 / §2.1, ADR-0051, migration 0091)

    /// This deployment's `world_id` — the outermost field of every protocol context binding
    /// (§6.2, §6.2.2, §6.2.3, §6.9) and of the Stream envelope AAD (§11.2 / §11.2.1).
    ///
    /// Callers should not use this directly. Go through `WorldResolver`, which resolves it **once**
    /// and pins it: this value must never be re-read and re-adopted per call, because a client that
    /// followed a changed answer would be silently migrated into another world by the relay
    /// (ADR-0051 §3.2 / §5).
    ///
    /// The RPC raises rather than returning null on an unbootstrapped deployment, so a transport
    /// success here always carries a real world.
    func getWorldID() async throws -> UUID {
        try await callReturningNoParams("get_world_id")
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

    /// ADR-0048 §10 — tell the server this device still holds the account's registered identity key.
    ///
    /// The liveness input to the dormancy gate. Called on launch and on foreground, NOT only when this
    /// device does crypto: a phone in daily use must never look dormant, and crypto work is far rarer
    /// than opening the app. Stamps only when the key byte-equals the stored one, so a device that is
    /// NOT the registered one cannot hold someone else's window open.
    ///
    /// Returns `stamped` | `not-registered` | `no-key-on-account`. Being un-registered is an ordinary
    /// Stage 0 state, so the server reports it rather than raising.
    @discardableResult
    func assertIdentityKey(pubkeyBase64: String) async throws -> String {
        try await callReturning(
            "assert_identity_key", params: PublishIdentityKeyParams(pubkeyBase64: pubkeyBase64))
    }

    /// ADR-0048 §10 — take the identity-key slot from a device that has gone quiet.
    ///
    /// NOT `claim_identity_key(p_force:)`, which ADR-0048 §3 rejected and which stays uncalled: that
    /// one destroys a LIVE device's access on demand. This succeeds only once the registered key has
    /// not been asserted for the dormancy window (30 days, server-side), so a phone in use can never be
    /// displaced — any single launch resets the clock. THROWS when the incumbent is still live, and
    /// that throw is the expected path for a genuine second device, not an error to shout about.
    ///
    /// Returns `registered` | `unchanged` | `reclaimed`.
    @discardableResult
    func reclaimIdentityKey(pubkeyBase64: String) async throws -> String {
        try await callReturning(
            "reclaim_identity_key", params: PublishIdentityKeyParams(pubkeyBase64: pubkeyBase64))
    }

    /// Store this device's APNs routing token for the signed-in account. Self-scoped via auth.uid()
    /// inside `upsert_push_token`; the token is an Apple address only, never content.
    @discardableResult
    func upsertPushToken(tokenHex: String, environment: PushTokenEnvironment, bundleID: String) async throws -> UUID {
        try await callReturning(
            "upsert_push_token",
            params: UpsertPushTokenParams(tokenHex: tokenHex, environment: environment, bundleID: bundleID))
    }

    /// Store ActivityKit push-to-start or per-activity update tokens (ADR-0029 Flavor C).
    @discardableResult
    func upsertLiveActivityPushToken(
        tokenHex: String,
        environment: PushTokenEnvironment,
        bundleID: String,
        tokenRole: LiveActivityPushTokenRole,
        clickID: UUID?,
        activityID: String?
    ) async throws -> UUID {
        try await callReturning(
            "upsert_live_activity_push_token",
            params: UpsertLiveActivityPushTokenParams(
                tokenHex: tokenHex,
                environment: environment,
                bundleID: bundleID,
                tokenRole: tokenRole,
                clickID: clickID,
                activityID: activityID))
    }

    /// Soft-delete the caller's account (30-day grace, then hard delete). Self-scoped;
    /// no params.
    func closeAccount() async throws {
        try await callVoidNoParams("close_account")
    }

    // MARK: - Family 2: Person and enrolment (data-model.md §7.3)

    /// Mint a person at the CLIENT-SUPPLIED `id` plus the caller's `primary` guardianship.
    /// Idempotent on `id` (migration 0013 — the phone owns the person id): first call creates,
    /// a guardian retry is a no-op, and the returned id always equals the passed `id`, so the
    /// enrolment write is resumable and a retry never mints a duplicate person.
    ///
    /// #813 — `firstNameCiphertextBase64` / `surnameCiphertextBase64` (migration 0079) carry the
    /// STRUCTURED name, each sealed under the SAME content key as the display name. Both default to `nil`,
    /// so existing call sites are unaffected and the row simply carries no structured name yet. The
    /// surname is optional by design.
    @discardableResult
    func createPerson(id: UUID,
                      displayNameCiphertextBase64: String,
                      isSelf: Bool = false,
                      ageBandCiphertextBase64: String? = nil,
                      firstNameCiphertextBase64: String? = nil,
                      surnameCiphertextBase64: String? = nil) async throws -> UUID {
        try await callReturning(
            "create_person",
            params: CreatePersonParams(id: id,
                                       displayNameCiphertextBase64: displayNameCiphertextBase64,
                                       isSelf: isSelf,
                                       ageBandCiphertextBase64: ageBandCiphertextBase64,
                                       firstNameCiphertextBase64: firstNameCiphertextBase64,
                                       surnameCiphertextBase64: surnameCiphertextBase64)
        )
    }

    /// Supersede a person's stale templates so fresh ones can be stored (family 6).
    /// Guardian-gated.
    func reenrollPerson(personID: UUID) async throws {
        try await callVoid("reenroll_person", params: ReenrollPersonParams(personID: personID))
    }

    /// ATOMIC self-family enrolment (migration 0036): ONE transactional RPC that inserts the person
    /// + the caller's primary guardianship + every embedding + the vault content-key wrap + an
    /// APPROVED opt-in + the group content-key wrap, all-or-nothing. Stands in for the old
    /// create_person → store_embedding × N → put_content_key_wraps[vault] → opt_in_person →
    /// approve_optin → put_content_key_wraps[group] sequence — so a mid-flow failure leaves NO
    /// half-state on the server. Idempotent + resumable on the client-owned id; the returned id
    /// always equals `id`. Auth-gated server-side (caller must be the person's guardian AND an admin
    /// of the target Click). E2EE/server-blind: name + age + templates are sealed ciphertext, the
    /// content key crosses only as the two wraps. The client computes ALL crypto in memory first.
    ///
    /// #813 — this is the FAMILY CAPTURE POINT for the structured name (migration 0079):
    /// `firstNameCiphertextBase64` / `surnameCiphertextBase64` are sealed under the SAME content key, at
    /// the SAME instant, as the templates + display name + age band, so the audience is identical. Every
    /// Click the child later joins INHERITS this one person row and never re-captures. Both default to
    /// `nil` (the surname is optional); on a server-side RESUME a `nil` is coalesced, never replaced, so a
    /// biometrics-only re-sync can't wipe a captured surname.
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
        firstNameCiphertextBase64: String? = nil,
        surnameCiphertextBase64: String? = nil
    ) async throws -> UUID {
        try await callReturning(
            "enrol_person",
            params: EnrolPersonParams(
                id: id,
                displayNameCiphertextBase64: displayNameCiphertextBase64,
                ageBandCiphertextBase64: ageBandCiphertextBase64,
                isSelf: isSelf,
                clickID: clickID,
                groupKeyVersionID: groupKeyVersionID,
                embeddings: embeddings,
                vaultWrappedContentKeyBase64: vaultWrappedContentKeyBase64,
                groupWrappedContentKeyBase64: groupWrappedContentKeyBase64,
                modelVersion: modelVersion,
                firstNameCiphertextBase64: firstNameCiphertextBase64,
                surnameCiphertextBase64: surnameCiphertextBase64))
    }

    // MARK: - Family 3: Click and membership (data-model.md §7.4)

    /// Mint a Click, the creator's admin membership, and the first group-key version.
    /// Returns the Click id. The name arrives as BASE64 CIPHERTEXT (sealed under the Click's group
    /// key client-side, migration 0023); the server stores only ciphertext, never a readable name.
    ///
    /// `purposes` is the Click's IMMUTABLE purpose set (migration 0078 / slice 812): written once,
    /// here, in the same transaction as the Click — there is no mutate path, so this is the ONLY
    /// moment a Click can ever acquire a purpose. Defaults to EMPTY, which is the norm today (the
    /// family auto-create declares none, and the purposes screen is a later slice, #817).
    ///
    /// `nameServerVisible` (migration 0134, ADR-0063 Decision 1) optionally publishes the SAME name in
    /// readable form. It does not replace the ciphertext and does not relax anything: `create_click`
    /// still refuses to mint a Click without a sealed name, which is what keeps every phone-created
    /// Click sealed. Default `nil` = no server-visible name, the state of every Click today. Send nil
    /// rather than `""` — the RPC refuses a blank name, because "" and nil are different facts about a
    /// Click.
    @discardableResult
    func createClick(
        nameCiphertextBase64: String,
        category: ClickCategory,
        purposes: [ClickPurpose] = [],
        nameServerVisible: String? = nil
    ) async throws -> UUID {
        try await callReturning(
            "create_click",
            params: CreateClickParams(
                nameCiphertextBase64: nameCiphertextBase64, category: category, purposes: purposes,
                nameServerVisible: nameServerVisible))
    }

    /// Read back a Click's IMMUTABLE purpose set (`get_click_purposes`, migration 0078 / slice 812) —
    /// what the About declaration and the later enforcement gates (#780's remaining slices, #782/#783)
    /// consume.
    ///
    /// Member-gated server-side, and it REFUSES a non-member fail-loud (the RPC raises) rather than
    /// serving an empty list — so an empty result unambiguously means "this Click declared no
    /// purposes" (an existing or family Click), never "you aren't entitled to see them". Server-blind:
    /// the rows are opaque enum tokens; human names resolve on-device.
    func getClickPurposes(clickID: UUID) async throws -> [ClickPurpose] {
        let rows: [ClickPurposeRow] = try await callTable(
            "get_click_purposes", params: FetchClickParams(clickID: clickID))
        return rows.map(\.purpose)
    }

    /// Return an invite token for a Click (admin-gated). `expiry` nil → server default
    /// (now + 7 days). `inviterNameCiphertextBase64` is the inviter's display name sealed under the
    /// Click group key (migration 0027); the server stores only ciphertext on the invite, so the
    /// invitee can decrypt who invited them from the group key in the link (ADR-0011). `nil` omits it.
    @discardableResult
    func createInvite(clickID: UUID, expiry: Date? = nil, inviterNameCiphertextBase64: String? = nil) async throws -> String {
        try await callReturning(
            "create_invite",
            params: CreateInviteParams(
                clickID: clickID, expiry: expiry,
                inviterNameCiphertextBase64: inviterNameCiphertextBase64))
    }

    // MARK: - Server-blind account display names (migration 0027)

    /// Set the caller's OWN display name as BASE64 CIPHERTEXT (sealed under the account vault key).
    /// Self-scoped server-side; the server stores only ciphertext. A plaintext name is NEVER sent.
    ///
    /// #813 — `firstNameCiphertextBase64` / `surnameCiphertextBase64` (migration 0079) carry the account
    /// holder's STRUCTURED name, sealed under the SAME vault key. Both default to `nil`, which the RPC's
    /// partial-update convention reads as "leave unchanged" — so an existing 1-arg caller can never wipe a
    /// structured name a newer surface captured.
    ///
    /// NOTE the audience: the vault key is the SELF/cross-device view, NOT readable by a Click admin. The
    /// admin-visible member name is `setMemberName` (group-key sealed, migration 0027), which #813 leaves
    /// as a single blob — restructuring it belongs to the school admin-match slices (#818/#819).
    func setMyDisplayName(nameCiphertextBase64: String,
                          firstNameCiphertextBase64: String? = nil,
                          surnameCiphertextBase64: String? = nil) async throws {
        try await callVoid(
            "set_my_display_name",
            params: SetMyDisplayNameParams(nameCiphertextBase64: nameCiphertextBase64,
                                           firstNameCiphertextBase64: firstNameCiphertextBase64,
                                           surnameCiphertextBase64: surnameCiphertextBase64))
    }

    /// Set the caller's OWN member name in a Click as BASE64 CIPHERTEXT (sealed under the Click group
    /// key). Member-gated server-side; the client calls it only once it holds the group key. The
    /// server stores only ciphertext (+ bumps `member_name_version`). A plaintext name is NEVER sent.
    func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws {
        try await callVoid(
            "set_member_name",
            params: SetMemberNameParams(clickID: clickID, nameCiphertextBase64: nameCiphertextBase64))
    }

    /// Store the caller's pending name (ECIES-sealed under the inviter's identity pubkey, base64) on
    /// their own pending membership in the invite's Click (migration 0027 / ADR-0011), so the
    /// admitting admin sees who they're admitting. A plaintext name is NEVER sent.
    func setPendingName(inviteToken: String, nameCiphertextBase64: String) async throws {
        try await callVoid(
            "set_pending_name",
            params: SetPendingNameParams(inviteToken: inviteToken, nameCiphertextBase64: nameCiphertextBase64))
    }

    /// List a Click's ACTIVE members for the member-list surface (member-gated server-side — a
    /// non-member gets an empty list). Each row carries the membership flags + the member name as
    /// BASE64 CIPHERTEXT (sealed under the group key); a co-member decrypts it on-device. A
    /// table-returning RPC.
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] {
        try await callTable("list_click_members", params: FetchClickParams(clickID: clickID))
    }

    /// Join a Click by invite token. Returns the (possibly pre-existing) membership id.
    @discardableResult
    func joinClick(inviteToken: String) async throws -> UUID {
        try await callReturning("join_click", params: JoinClickParams(inviteToken: inviteToken))
    }

    /// A20 — preview an Organisation invitation before accepting. Empty result means
    /// unavailable (expired / revoked / used / malformed); never a distinguishing error.
    func peekOrganisationInvitation(token: String) async throws -> OrganisationInvitationPeek? {
        let rows: [OrganisationInvitationPeek] = try await callTable(
            "peek_organisation_invitation",
            params: OrganisationInvitationTokenParams(invitationToken: token))
        return rows.first
    }

    /// A20 — redeem an Organisation invitation. Binds membership from `auth.uid()` and
    /// activates any seat held for the invitation. Returns the organisation id.
    @discardableResult
    func acceptOrganisationInvitation(token: String) async throws -> UUID {
        try await callReturning(
            "accept_organisation_invitation",
            params: OrganisationInvitationTokenParams(invitationToken: token))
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
    ///
    /// NOTE: `propose_capture` / `accept_capture` are the PARKED billing overlay (migration 0007 /
    /// ADR-0012) — left in place untouched. The way the photographer role is actually granted in the
    /// beta is the request-and-approve flow below (migration 0058 / ADR-0025), which is decoupled from
    /// billing and does not consult the licence gate.
    ///
    /// GRANTS THE ROLE ONLY, NEVER MEMBERSHIP (migration 0101). It **raises** unless the caller is
    /// already an ACTIVE member: it used to accept a pending member and write `state = 'active'`
    /// alongside the grant, which made it a second, ungated admission path — no `is_admin` check, no
    /// group-key distribution (ADR-0011 / PROTOCOL.md §6.2, which the admin device performs *before*
    /// admitting), no `member-request-approved` notification, and no `admitted_at` re-stamp, so a
    /// re-joining member came back active, keyless, and holding the Stream join window of their
    /// original admission. It also now stamps `capture_request_state = .selfGranted` in the same
    /// statement as the grant, so the grant and its provenance can never come apart, and it is a no-op
    /// for a member who already holds the role (so an existing `.approved` provenance is never
    /// rewritten).
    func acceptCapture(clickID: UUID) async throws {
        try await callVoid("accept_capture", params: AcceptCaptureParams(clickID: clickID))
    }

    // MARK: - Photographer role request-and-approve (migration 0058 / ADR-0025)

    /// The MEMBER asks to become a photographer in a Click. Self-scoped + member-gated server-side;
    /// stamps `capture_request_state = requested`. Does NOT flip `can_capture` — only an admin's
    /// approval does. Idempotent (a no-op while already requested/approved; a declined member may
    /// re-request). Decoupled from billing (does not consult the licence gate).
    func requestCapture(clickID: UUID) async throws {
        try await callVoid("request_capture", params: RequestCaptureParams(clickID: clickID))
    }

    /// An ADMIN grants the photographer role to a member who requested it. Admin-gated; flips
    /// `can_capture = true` and stamps `approved`, but ONLY on an outstanding `requested` (never
    /// conjures the role onto a member who didn't ask). Idempotent no-op otherwise.
    func approveCapture(clickID: UUID, accountID: UUID) async throws {
        try await callVoid(
            "approve_capture",
            params: CaptureDecisionParams(clickID: clickID, accountID: accountID))
    }

    /// An ADMIN turns a photographer request down. Admin-gated; stamps `declined` WITHOUT granting
    /// `can_capture` (and without revoking an existing grant). The member may request again later.
    /// Idempotent no-op when there's no outstanding request.
    func declineCapture(clickID: UUID, accountID: UUID) async throws {
        try await callVoid(
            "decline_capture",
            params: CaptureDecisionParams(clickID: clickID, accountID: accountID))
    }

    /// An ADMIN revokes an existing photographer grant. Admin-gated; flips `can_capture = false` and
    /// resets `capture_request_state = none` so the member may request again. Idempotent no-op when
    /// the target is not currently a photographer. Does NOT remove the member from the Click.
    func revokeCapture(clickID: UUID, accountID: UUID) async throws {
        try await callVoid(
            "revoke_capture",
            params: CaptureDecisionParams(clickID: clickID, accountID: accountID))
    }

    /// The MEMBER withdraws their OWN photographer grant (migration 0083 / ADR-0025 §6). Self-scoped and
    /// member-gated server-side — deliberately NOT admin-gated: no admin approves it and no admin can
    /// block it, because a consent its subject cannot withdraw is not a consent (POPIA s.11(2)(b) /
    /// GDPR Art. 7(3)). Flips `can_capture = false` and resets `capture_request_state = none` (not
    /// `declined` — the member wasn't turned down, and `none` is what lets `request_capture` work again).
    /// Idempotent no-op when the caller isn't currently a photographer. Notifies nobody. Does NOT remove
    /// the member from the Click, and triggers NO group-key rotation (they stay a member and keep the key).
    ///
    /// Reuses `RequestCaptureParams` — the wire shape is identical (`p_click_id` alone), because both are
    /// self-scoped: the subject is `auth.uid()` server-side, never a parameter.
    func relinquishCapture(clickID: UUID) async throws {
        try await callVoid("relinquish_capture", params: RequestCaptureParams(clickID: clickID))
    }

    /// The MEMBER withdraws their OWN outstanding photographer request, before any admin has acted
    /// (migration 0084 / ADR-0025 §6.5). Self-scoped and member-gated server-side — deliberately NOT
    /// admin-gated, for the same reason as `relinquishCapture`: no admin approves it and no admin can
    /// block it. Resets `capture_request_state = none` (not `declined` — `declined` is an ADMIN's
    /// decision, and stamping it here would attribute the act to an admin who never made one).
    ///
    /// Leaves `can_capture` UNTOUCHED, unlike `relinquishCapture`. A membership can hold a genuine grant
    /// AND an outstanding request at once — `request_capture` does not require `can_capture = false` — so
    /// clearing it here would silently strip a grandfathered photographer's real grant. Giving up a grant
    /// in force is `relinquishCapture`'s act, not this one.
    ///
    /// Idempotent no-op when there's no outstanding request. Notifies nobody: nothing is dispatched about
    /// a request while it waits, and the admin's queue is a live read, so it simply stops appearing.
    ///
    /// Reuses `RequestCaptureParams` — the wire shape is identical (`p_click_id` alone), because both are
    /// self-scoped: the subject is `auth.uid()` server-side, never a parameter.
    func cancelCaptureRequest(clickID: UUID) async throws {
        try await callVoid("cancel_capture_request", params: RequestCaptureParams(clickID: clickID))
    }

    /// An ADMIN grants the photographer role to their OWN membership in ONE atomic call (migration 0083 /
    /// ADR-0025 §6). Admin-gated server-side and it RAISES for a non-admin — a client bug must fail loud,
    /// not no-op silently. Deliberately not `requestCapture` + `approveCapture` back to back: that is two
    /// round-trips and not atomic, and a failure between them strands the admin in `requested`, where they
    /// would see THEMSELVES in their own "Wants to be a photographer" queue.
    ///
    /// Stamps `capture_request_state = self_granted`, never `approved`, so an audit trail can tell an
    /// admin granting themselves from a member who asked and an admin who said yes. Self-scoped — it
    /// cannot reach another account; granting to someone else still needs their request + `approveCapture`.
    func selfGrantCapture(clickID: UUID) async throws {
        try await callVoid("self_grant_capture", params: RequestCaptureParams(clickID: clickID))
    }

    /// List the members with an OUTSTANDING photographer request for the admin's approve/decline queue.
    /// Admin-gated *inside the query* — a non-admin caller gets an empty result (the queue is invisible
    /// to non-admins), not an error. Each row carries the member name as BASE64 CIPHERTEXT (sealed under
    /// the group key); the admin co-member decrypts it on-device. A table-returning RPC.
    func listPendingCaptureRequests(clickID: UUID) async throws -> [CaptureRequestRow] {
        try await callTable("list_pending_capture_requests", params: FetchClickParams(clickID: clickID))
    }

    // MARK: - Family 3 reads + invite lifecycle (migration 0016)

    /// List the caller's Clicks for the browse list (member-scoped, no params). Each row
    /// carries the membership flags + a member **count** (a named roster is deferred — the
    /// account-identity gap). A table-returning RPC.
    func listMyClicks() async throws -> [MyClickRow] {
        try await callTableNoParams("list_my_clicks")
    }

    /// Cheap hub-bundle revision stamp (migration 0070). Membership-scoped; no ciphertext.
    func getMyClicksHubRevision() async throws -> ClicksHubRevisionRow {
        let rows: [ClicksHubRevisionRow] = try await callTableNoParams("get_my_clicks_hub_revision")
        guard let row = rows.first else {
            throw RpcError(rpc: "get_my_clicks_hub_revision", underlying: EmptyHubRevisionResponse())
        }
        return row
    }

    /// Map the caller's OWN guarded people to the REAL (non-family) Clicks they're opted into, with
    /// the opt-in state and whether the caller administers each Click (migration 0018). One flat read
    /// the two exposure-pill surfaces (Clicks UX pass items 4/5) slice differently — by person for the
    /// Family-screen person cards, by Click for the Clicks-list rows. Guardianship-gated server-side
    /// (only the caller's people) and family Clicks excluded, so a row always names a real shared Click.
    /// A no-parameter table-returning RPC.
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] {
        try await callTableNoParams("list_my_people_click_exposure")
    }

    /// Read the caller's OWN people with each person's display name as BASE64 CIPHERTEXT and a
    /// `nameNeedsBackfill` flag (migration 0020). Guardianship-gated server-side; the owner
    /// decrypts each name on-device with the content key recovered from their vault wrap. The
    /// legacy plaintext name is NEVER returned over the wire — an unconverted legacy row carries a
    /// nil ciphertext and the caller falls back to its local roster name. A no-parameter
    /// table-returning RPC.
    func fetchMyPersons() async throws -> [MyPersonRow] {
        try await callTableNoParams("fetch_my_persons")
    }

    /// Preview an invite before joining (Plan 3). Returns `nil` when the token is invalid,
    /// expired, or revoked — the RPC yields no rows, which is a normal not-found, not an error.
    func peekInvite(token: String) async throws -> PeekInviteRow? {
        let rows: [PeekInviteRow] = try await callTable("peek_invite", params: PeekInviteParams(token: token))
        return rows.first
    }

    /// Revoke a still-pending invite token so it can no longer be joined. Admin-gated.
    func revokeInvite(token: String) async throws {
        try await callVoid("revoke_invite", params: RevokeInviteParams(token: token))
    }

    // MARK: - Family 3 admit-gated membership (migration 0017, PROTOCOL.md §6.2)

    /// List the accounts awaiting admission to a Click (state='pending') for the admin's admit
    /// queue. Admin-gated *inside the query* — a non-admin caller gets an empty result (the
    /// pending queue is invisible to non-admins), not an error. A table-returning RPC.
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow] {
        try await callTable("list_pending_members", params: FetchClickParams(clickID: clickID))
    }

    /// Admit a pending member: flips their membership pending → active (admin-gated; idempotent
    /// no-op for a non-pending member). NOTE: the group-key DISTRIBUTION is the admin device's
    /// job (`GroupKeyService` / `CryptoCore.distributeCurrentGroupKey` + `distribute_group_key`),
    /// done BEFORE this call — this RPC only flips the state, so a member is never activated
    /// without first holding the Click's group key.
    func admitMember(clickID: UUID, accountID: UUID) async throws {
        try await callVoid("admit_member", params: AdmitMemberParams(clickID: clickID, accountID: accountID))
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

    /// Escrow the caller's own group-key vault wrap for one version (migration 0054, ADR-0019
    /// Option B). Admin-gated on the resolved Click; idempotent on (account, version). The wrap is
    /// base64 of the group key sealed under the account's iCloud-escrowed vault key. A `void` RPC.
    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: String) async throws {
        try await callVoid(
            "put_group_key_vault_wrap",
            params: PutGroupKeyVaultWrapParams(
                groupKeyVersionID: groupKeyVersionID, wrappedGroupKeyBase64: wrappedGroupKey))
    }

    /// Read back the caller's own group-key vault wraps for a Click, all versions (migration 0054,
    /// ADR-0019 Option B recovery). Member-gated. Opaque base64 — the recovered vault key unseals
    /// each on-device. A table-returning RPC.
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapRow] {
        try await callTable("fetch_my_group_key_vault_wraps", params: FetchClickParams(clickID: clickID))
    }

    /// List a Click's APPROVED recognised PEOPLE — the opted-in persons (distinct from members/
    /// accounts), for the member-facing "Recognised people" list (Clicks UX wave-2 #6, migration
    /// 0028). Member-gated server-side (a non-member gets an empty list). Each row carries the
    /// person's display name as BASE64 CIPHERTEXT (sealed under the person's content key) plus the
    /// `.group` content-key wrap + its version a member decrypts the name with on-device — the server
    /// returns no readable name. A table-returning RPC.
    func listClickRecognisedPeople(clickID: UUID) async throws -> [RecognisedPersonRow] {
        try await callTable("list_click_recognised_people", params: FetchClickParams(clickID: clickID))
    }

    // MARK: - Family 1 remainder: account data export (data-model.md §7.2)

    /// Export the caller's full data subject record (POPIA/GDPR). Self-scoped; no params.
    /// Returns the opaque `jsonb` blob the RPC assembles — its shape is owned server-side.
    func exportMyData() async throws -> ExportedAccountData {
        try await callReturningNoParams("export_my_data")
    }

    // MARK: - Family 2 remainder: person + guardianship lifecycle (data-model.md §7.3)

    /// Edit a person's display name and/or age band and/or (#813) STRUCTURED first name + surname, all as
    /// BASE64 CIPHERTEXT (sealed under the person's content key, migrations 0020 + 0025 + 0079).
    /// Guardian-gated. `nil` args leave the corresponding field unchanged; a plaintext name or age band is
    /// NEVER sent.
    ///
    /// #813 — this is the PROPAGATION seam. A guardian filling or correcting a surname on the FAMILY record
    /// calls this; because there is exactly ONE person row and every inheriting Click reads THAT row, the
    /// edit is immediately what every school / peer Click reads. Nothing fans out; nothing can drift. It is
    /// also the structured-name BACKFILL write — the client seals first + surname from its LOCAL roster (the
    /// server never ships a plaintext name down) and writes them here.
    func updatePerson(personID: UUID,
                      displayNameCiphertextBase64: String? = nil,
                      ageBandCiphertextBase64: String? = nil,
                      firstNameCiphertextBase64: String? = nil,
                      surnameCiphertextBase64: String? = nil) async throws {
        try await callVoid(
            "update_person",
            params: UpdatePersonParams(personID: personID,
                                       displayNameCiphertextBase64: displayNameCiphertextBase64,
                                       ageBandCiphertextBase64: ageBandCiphertextBase64,
                                       firstNameCiphertextBase64: firstNameCiphertextBase64,
                                       surnameCiphertextBase64: surnameCiphertextBase64)
        )
    }

    /// Propose a co-guardian for a person (the propose half of a two-sided grant).
    /// Guardian-gated: only an existing guardian of the person may propose. Writes
    /// a durable pending proposal naming `proposedAccountID` (migration 0030).
    func proposeGuardian(personID: UUID, proposedAccountID: UUID) async throws {
        try await callVoid(
            "propose_guardian",
            params: ProposeGuardianParams(personID: personID, proposedAccountID: proposedAccountID)
        )
    }

    /// Accept a co-guardian invitation for oneself (the accept half). Mints the
    /// guardianship row ONLY if the caller is the named `proposedAccountID` of a
    /// live proposal for this person; otherwise the server fails loud and mints
    /// nothing (migration 0030 — server-enforced two-sided consent).
    func acceptGuardian(personID: UUID) async throws {
        try await callVoid("accept_guardian", params: AcceptGuardianParams(personID: personID))
    }

    /// Withdraw a pending co-guardian proposal. Guardian-gated, idempotent
    /// (migration 0030).
    func revokeGuardianProposal(personID: UUID, proposedAccountID: UUID) async throws {
        try await callVoid(
            "revoke_guardian_proposal",
            params: RevokeGuardianProposalParams(personID: personID, proposedAccountID: proposedAccountID)
        )
    }

    /// Hand a person's primary guardianship to another account. Guardian-gated.
    func handoverPerson(personID: UUID, newAccountID: UUID) async throws {
        try await callVoid(
            "handover_person",
            params: HandoverPersonParams(personID: personID, newAccountID: newAccountID)
        )
    }

    /// PURGE a person server-side: their content-key wraps, embeddings, opt-ins, event exclusions,
    /// pending guardian proposals + requests, guardianships, and finally the person row — in FK-safe
    /// order, all-or-nothing (migration 0056). Guardian-gated server-side (only a guardian of the person
    /// may purge them; a non-guardian fails loud) and idempotent (an already-gone person is a no-op). This
    /// is the SERVER half of "delete must purge the server": deleting a person on-device left these rows
    /// behind, which let the #473 reinstall-heal resurrect the person. A `void` RPC.
    func deletePerson(personID: UUID) async throws {
        try await callVoid("delete_person", params: DeletePersonParams(personID: personID))
    }

    // MARK: - Family 2 remainder: Click-scoped co-guardianship requests (#339, backend PR #391)

    /// Ask to co-guardian an EXISTING child record (the second-guardian path for the duplicate-child
    /// case, #339). Gated server-side: the caller must be a member of `clickID` AND the child must be
    /// opted into that Click — so the request only ever fires off the on-device, Click-scoped duplicate
    /// match, and the "already enrolled?" knowledge never crosses the Click boundary. Returns the
    /// request id, or `nil` when the caller is ALREADY a guardian of the child (no request minted — the
    /// server short-circuits the no-op). Idempotent: a repeated ask returns the existing pending request.
    @discardableResult
    func requestGuardianship(personID: UUID, clickID: UUID) async throws -> UUID? {
        try await callReturning(
            "request_guardianship",
            params: RequestGuardianshipParams(personID: personID, clickID: clickID)
        )
    }

    /// The canonical guardian's inbox: the pending co-guardianship requests for children they guard
    /// (`list_guardianship_requests_for_me`). Guardianship-gated server-side — a caller who guards no
    /// child with a pending request gets an empty list. A no-parameter table-returning RPC.
    func listGuardianshipRequestsForMe() async throws -> [GuardianshipRequestRow] {
        try await callTableNoParams("list_guardianship_requests_for_me")
    }

    /// Grant co-guardianship to the requester (`accept_guardianship_request`). The requester becomes a
    /// co-guardian of the EXISTING record — same effect as `accept_guardian`, riding the existing key
    /// distribution server-side, so no duplicate Person record is ever minted. Canonical-guardian-gated.
    func acceptGuardianshipRequest(requestID: UUID) async throws {
        try await callVoid(
            "accept_guardianship_request",
            params: AcceptGuardianshipRequestParams(requestID: requestID))
    }

    /// Decline a pending co-guardianship request (`decline_guardianship_request`). The requester is NOT
    /// added; the request is closed. Canonical-guardian-gated.
    func declineGuardianshipRequest(requestID: UUID) async throws {
        try await callVoid(
            "decline_guardianship_request",
            params: DeclineGuardianshipRequestParams(requestID: requestID))
    }

    /// Pause (or record the reason for pausing) a person's biometric processing.
    /// Guardian-gated.
    func setBiometricPause(personID: UUID, reason: String? = nil) async throws {
        try await callVoid(
            "set_biometric_pause",
            params: SetBiometricPauseParams(personID: personID, reason: reason)
        )
    }

    // MARK: - Family 3 remainder: click governance (data-model.md §7.4)

    /// Edit a Click's name and/or category. Admin-gated. `nil` args leave fields unchanged. The sealed
    /// name arrives as BASE64 CIPHERTEXT (re-sealed under the Click's group key client-side, migration
    /// 0023). This is also the lazy-migration backfill write.
    ///
    /// `nameServerVisible` / `clearNameServerVisible` (migration 0134, ADR-0063 Decision 1) publish or
    /// drop the Click's name in READABLE form. Passing `nil` for `nameServerVisible` leaves a published
    /// name standing — it does not clear it; clearing is the separate flag, because "" and nil are
    /// different facts about a Click and a sentinel would collapse them. The RPC refuses a blank name
    /// and refuses set-and-clear together, both fail-loud.
    ///
    /// There is no "send both names together" requirement: the two are resolved by PRECEDENCE
    /// (ADR-0063 §3.6) — where a readable name exists it IS the Click's name — so a rename that sends
    /// only the ciphertext is legal and leaves the published name standing.
    func updateClick(clickID: UUID,
                     nameCiphertextBase64: String? = nil,
                     category: ClickCategory? = nil,
                     nameServerVisible: String? = nil,
                     clearNameServerVisible: Bool? = nil) async throws {
        try await callVoid(
            "update_click",
            params: UpdateClickParams(clickID: clickID,
                                      nameCiphertextBase64: nameCiphertextBase64,
                                      category: category,
                                      nameServerVisible: nameServerVisible,
                                      clearNameServerVisible: clearNameServerVisible)
        )
    }

    /// Grant or revoke a member's admin (governance) rights. Admin-gated.
    func setAdmin(clickID: UUID, accountID: UUID, isAdmin: Bool) async throws {
        try await callVoid(
            "set_admin",
            params: SetAdminParams(clickID: clickID, accountID: accountID, isAdmin: isAdmin)
        )
    }

    // MARK: - Streaming Click controls (migration 0052)

    /// Turn this Click's streaming on/off (`set_streaming_enabled`). Admin-gated; the RPC rejects a
    /// family-category Click. Fails loud on the caller (no silent fallback) — the view reverts its toggle.
    func setStreamingEnabled(clickID: UUID, enabled: Bool) async throws {
        try await callVoid(
            "set_streaming_enabled",
            params: SetStreamingEnabledParams(clickID: clickID, enabled: enabled)
        )
    }

    /// Set this Click's stream retention window in days (`set_stream_ttl_days`). Admin-gated; the RPC
    /// enforces 7…90. Fails loud — the inline editor reverts the day count on a rejected write.
    func setStreamTtlDays(clickID: UUID, days: Int) async throws {
        try await callVoid(
            "set_stream_ttl_days",
            params: SetStreamTtlDaysParams(clickID: clickID, days: days)
        )
    }

    /// Set the CALLER's OWN per-Click receive preference (`set_receive_scope`, off/mine/all). Caller-
    /// scoped + member-gated server-side; the RPC rejects `all` for an ordinary member of a school
    /// Click. The lightweight `ApiClient` wrapper the Clicks member surface uses (the streaming-relay
    /// seam has its own equivalent for the Stream UI — distinct surfaces, not a duplicate on one client).
    func setReceiveScope(clickID: UUID, scope: ReceiveScope) async throws {
        try await callVoid(
            "set_receive_scope",
            params: SetMemberReceiveScopeParams(clickID: clickID, scope: scope)
        )
    }

    /// Set the CALLER's OWN per-Click Stream push-poke preference (`set_stream_notifications_enabled`).
    /// Caller-scoped + member-gated server-side; orthogonal to `receive_scope` — this gates APNs pokes
    /// only, not in-app stream delivery. The lightweight `ApiClient` wrapper the Clicks member surface uses.
    func setStreamNotificationsEnabled(clickID: UUID, enabled: Bool) async throws {
        try await callVoid(
            "set_stream_notifications_enabled",
            params: SetStreamNotificationsEnabledParams(clickID: clickID, enabled: enabled)
        )
    }

    /// Leave a Click oneself. Self-scoped to the caller's own membership.
    func leaveClick(clickID: UUID) async throws {
        try await callVoid("leave_click", params: FetchClickParams(clickID: clickID))
    }

    /// Remove another member from a Click. Admin-gated.
    func removeMember(clickID: UUID, accountID: UUID) async throws {
        try await callVoid(
            "remove_member",
            params: RemoveMemberParams(clickID: clickID, accountID: accountID)
        )
    }

    /// Archive a Click (soft, reversible). Admin-gated.
    func archiveClick(clickID: UUID) async throws {
        try await callVoid("archive_click", params: FetchClickParams(clickID: clickID))
    }

    /// Delete a Click (hard). Admin-gated.
    func deleteClick(clickID: UUID) async throws {
        try await callVoid("delete_click", params: FetchClickParams(clickID: clickID))
    }

    // MARK: - Family 4 remainder: opt-in rejection / opt-out (data-model.md §7.5)

    /// Admin rejects a pending opt-in. The accept half's negative path.
    func rejectOptin(optinID: UUID, reason: String? = nil) async throws {
        try await callVoid("reject_optin", params: RejectOptinParams(optinID: optinID, reason: reason))
    }

    /// A guardian opts a person back out of a Click (revokes recognition consent).
    /// Guardian-gated.
    func optOutPerson(clickID: UUID, personID: UUID) async throws {
        try await callVoid(
            "opt_out_person",
            params: OptOutPersonParams(clickID: clickID, personID: personID)
        )
    }

    /// An ADMIN removes a recognised person from a Click's recognition roster (`admin_remove_person`,
    /// migration 0053 / ADR-0018) — the admin's roster-curation lever in the immediate-opt-in consent
    /// model. `is_admin`-gated server-side (distinct from `opt_out_person`, which is the guardian's own-
    /// child path): a non-admin's call fails loud. The removal STANDS — the opt-in is marked 'rejected' so
    /// a guardian cannot silently re-add the child, and the person's group-key wraps for the Click are
    /// dropped. Forward-only: it stops future recognition but cannot recall photos already streamed/taken.
    func adminRemovePerson(clickID: UUID, personID: UUID) async throws {
        try await callVoid(
            "admin_remove_person",
            params: AdminRemovePersonParams(clickID: clickID, personID: personID)
        )
    }

    /// A guardian sets whether one recognised child APPEARS in shared (published) copies for THIS Click —
    /// the per-child "distribute" / "Appear in shared photos" toggle (`optin.distribute`, migration 0052).
    /// `is_guardian`-gated server-side: a non-guardian's call fails loud (the model reverts the optimistic
    /// row). Distribution-OFF makes the child blurred in every published copy while staying recognised /
    /// clear in the photographer's own My Photos copy; the seal path enforces it fail-closed.
    ///
    /// FORWARD-ONLY BY DESIGN — the RPC deliberately never touches the distribution-revoked marker, so
    /// turning this off leaves already-published copies flowing. Stopping those is `withdrawDistribution`,
    /// a different act; do not reach for this one to do that job.
    func setDistribution(clickID: UUID, personID: UUID, distribute: Bool) async throws {
        try await callVoid(
            "set_distribution",
            params: SetDistributionParams(personID: personID, clickID: clickID, distribute: distribute)
        )
    }

    /// A guardian STOPS ONWARD DELIVERY of the photos of one dependent this Click has already published
    /// (`withdraw_distribution`, migration 0045). `is_guardian`-gated server-side: a non-guardian's call
    /// fails loud. Immediate and unconditional — it waits on no admin and no photographer.
    ///
    /// The RPC advances the Click's distribution epoch and stamps the per-(person, Click) revoked marker at
    /// the new value, which is what delivery-gate clause 5 compares each blob's `consent_epoch` against:
    /// every blob published before this moment that has the dependent as a subject stops being handed out,
    /// and `fetch_stream_blob_ciphertext` refuses it. In the same transaction it writes `distribute=false`,
    /// so nothing new goes out either.
    ///
    /// NOTHING IS DESTROYED. The blobs stay `live` with their storage objects and expire on their own
    /// retention clock — denial, not a shred. A shred could not be undone, would foreclose the photographer
    /// correction loop, and would destroy a photo other families' children are in on one parent's action.
    ///
    /// Called through `callVoid`, which does NOT auto-retry: a mutation whose POST may already have
    /// committed is the caller's to re-issue (#451). Re-issuing IS safe here — the marker is `greatest(old,
    /// new)`, so a repeat can only ever deny more, never less — but the retry stays an explicit act.
    /// The RPC's return (the new epoch) is discarded: nothing on the client is keyed by it.
    func withdrawDistribution(clickID: UUID, personID: UUID) async throws {
        try await callVoid(
            "withdraw_distribution",
            params: WithdrawDistributionParams(personID: personID, clickID: clickID)
        )
    }

    // MARK: - Family 5: premises (data-model.md §7.6)

    /// List every premises of the caller's Clicks (active+pending memberships) — the read the
    /// on-device premises-scoped recognition union evaluates against (migration 0021). Plaintext
    /// polygons (v1). The server has NO geo engine and never learns the device location; the client
    /// filters by its `can_capture` Clicks (`listMyClicks`) and runs point-in-polygon + the event
    /// window locally (PROTOCOL.md §7.9). A no-parameter table-returning RPC.
    func listMyPremises() async throws -> [PremisesRow] {
        try await callTableNoParams("list_my_premises")
    }

    /// Add a permanent premises geofence to a Click. Admin-gated. Returns the premises id.
    @discardableResult
    func addPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon) async throws -> UUID {
        try await callReturning(
            "add_premises",
            params: AddPremisesParams(clickID: clickID, label: label, polygon: polygon)
        )
    }

    /// Add a time-bounded event premises (fires parent notifications). Admin-gated.
    /// Returns the premises id.
    @discardableResult
    func addEventPremises(
        clickID: UUID,
        label: String,
        polygon: GeoJSONPolygon,
        startAt: Date,
        endAt: Date,
        notifyCopy: String? = nil
    ) async throws -> UUID {
        try await callReturning(
            "add_event_premises",
            params: AddEventPremisesParams(
                clickID: clickID, label: label, polygon: polygon,
                startAt: startAt, endAt: endAt, notifyCopy: notifyCopy
            )
        )
    }

    /// Extend an event premises' end time. Admin-gated.
    func extendEvent(premisesID: UUID, newEndAt: Date) async throws {
        try await callVoid(
            "extend_event",
            params: ExtendEventParams(premisesID: premisesID, newEndAt: newEndAt)
        )
    }

    /// Rewrite BOTH ends of an event premises' window (#438). Admin-gated; event-kind only; the backend
    /// re-validates `endsAt > startsAt`. Unlike `extendEvent` (end-only), this makes the start editable too.
    func updateEventWindow(premisesID: UUID, startsAt: Date, endsAt: Date) async throws {
        try await callVoid(
            "update_event_window",
            params: UpdateEventWindowParams(eventID: premisesID, startsAt: startsAt, endsAt: endsAt)
        )
    }

    /// Flip one premises between PERMANENT and TIME-LIMITED (#438 — the place/event UI unification). Pass
    /// both dates to make it an event (window set), or both `nil` to make it permanent (window cleared);
    /// the backend rejects exactly one. Admin-gated; `endsAt > startsAt` re-validated when set.
    func setPremisesWindow(premisesID: UUID, startsAt: Date?, endsAt: Date?) async throws {
        try await callVoid(
            "set_premises_window",
            params: SetPremisesWindowParams(premisesID: premisesID, startsAt: startsAt, endsAt: endsAt)
        )
    }

    /// Edit a premises' label and/or polygon. Admin-gated. `nil` args leave fields unchanged.
    func updatePremises(premisesID: UUID, label: String? = nil, polygon: GeoJSONPolygon? = nil) async throws {
        try await callVoid(
            "update_premises",
            params: UpdatePremisesParams(premisesID: premisesID, label: label, polygon: polygon)
        )
    }

    /// Delete a premises geofence. Admin-gated.
    func deletePremises(premisesID: UUID) async throws {
        try await callVoid("delete_premises", params: DeletePremisesParams(premisesID: premisesID))
    }

    /// Exclude a specific person from an event premises' recognition. Admin-gated.
    func eventExcludePerson(premisesID: UUID, personID: UUID) async throws {
        try await callVoid(
            "event_exclude_person",
            params: EventExcludePersonParams(premisesID: premisesID, personID: personID)
        )
    }

    // MARK: - Family 6 remainder: content-key wraps, rotation, pubkey (data-model.md §7.7) [P]

    /// Store a person's content-key wraps (vault and/or group). Guardian-gated; upserts
    /// each wrap in place. Returns the number of wraps written.
    @discardableResult
    func putContentKeyWraps(personID: UUID, wraps: [ContentKeyWrap]) async throws -> Int {
        try await callReturning(
            "put_content_key_wraps",
            params: PutContentKeyWrapsParams(personID: personID, wraps: wraps)
        )
    }

    /// Rotate a Click's group key on a membership change with optimistic concurrency on
    /// `expectedVersion` (PROTOCOL.md §6.4/§6.5/§9; migration 0031). Admin-gated, atomic. Installs
    /// `newVersion`, stores each REMAINING member's new wrap, carries over the re-wrapped roster
    /// content keys, re-seals the group-key-sealed PII (Click name + member names) under the new
    /// version, revokes live invites, and deletes `removedAccountID`'s old wraps. Returns the new
    /// group-key-version id. All crypto is done on the admin device; this carries only ciphertext.
    @discardableResult
    func rotateGroupKey(
        clickID: UUID,
        expectedVersion: Int,
        newVersion: Int,
        memberWraps: [MemberWrap],
        rewrappedContentKeys: [RewrappedContentKey] = [],
        nameReseals: GroupNameReseals = GroupNameReseals(),
        removedAccountID: UUID? = nil
    ) async throws -> UUID {
        try await callReturning(
            "rotate_group_key",
            params: RotateGroupKeyParams(
                clickID: clickID,
                expectedVersion: expectedVersion,
                newVersion: newVersion,
                memberWraps: memberWraps,
                rewrappedContentKeys: rewrappedContentKeys,
                nameReseals: nameReseals,
                removedAccountID: removedAccountID
            )
        )
    }

    /// Fetch the admin device's pre-rotation re-seal inputs (migration 0031): the Click name
    /// ciphertext + each active member's account_id, identity public key, and member-name
    /// ciphertext/version — all opaque base64 — so the admin re-seals every group-key-sealed name
    /// under the new version. Admin-gated server-side (a non-admin gets an empty list). A
    /// table-returning RPC.
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputRow] {
        try await callTable("fetch_rotation_reseal_inputs", params: FetchClickParams(clickID: clickID))
    }

    /// Fetch an account's identity public key (the wrap target; public by construction).
    /// Returns base64, or `nil` if the account has not published a key yet.
    func fetchAccountPubkey(accountID: UUID) async throws -> String? {
        try await callReturning(
            "fetch_account_pubkey",
            params: FetchAccountPubkeyParams(accountID: accountID)
        )
    }

    /// Fetch an OWNED person's `vault_key` content-key wrap (migration 0029) — the home-Click-
    /// independent content-key recovery seam the name/age-band backfill uses. Returns base64 of the
    /// opaque wrap bytes, or `nil` when the person has no vault wrap (an unconverted/foreign row).
    /// Guardian-gated server-side: only the owner / a guardian may read back their own person's wrap.
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> String? {
        try await callReturning(
            "fetch_my_person_vault_wrap",
            params: FetchMyPersonVaultWrapParams(personID: personID)
        )
    }

    // MARK: - Family 7: licences and billing (data-model.md §7.8)

    /// Reconcile a subscription from the billing provider (e.g. an Apple IAP receipt).
    /// Idempotent on (provider, externalRef). Returns the subscription id.
    @discardableResult
    func syncSubscription(
        provider: SubscriptionProvider,
        externalRef: String,
        seats: Int,
        tier: String? = nil,
        renewsAt: Date? = nil,
        trialEndsAt: Date? = nil
    ) async throws -> UUID {
        try await callReturning(
            "sync_subscription",
            params: SyncSubscriptionParams(
                provider: provider, externalRef: externalRef, seats: seats,
                tier: tier, renewsAt: renewsAt, trialEndsAt: trialEndsAt
            )
        )
    }

    /// Offer a licence seat to another account (the propose half). Subscription-owner-gated.
    func assignLicence(licenceID: UUID, assigneeAccountID: UUID) async throws {
        try await callVoid(
            "assign_licence",
            params: AssignLicenceParams(licenceID: licenceID, assigneeAccountID: assigneeAccountID)
        )
    }

    /// Accept a licence seat offered to oneself (the accept half).
    func acceptLicence(licenceID: UUID) async throws {
        try await callVoid("accept_licence", params: AcceptLicenceParams(licenceID: licenceID))
    }

    /// Revoke a licence seat. Subscription-owner-gated.
    func revokeLicence(licenceID: UUID) async throws {
        try await callVoid("revoke_licence", params: RevokeLicenceParams(licenceID: licenceID))
    }

    /// Transfer a licence seat to a different account. Subscription-owner-gated.
    func transferLicence(licenceID: UUID, newAssignee: UUID) async throws {
        try await callVoid(
            "transfer_licence",
            params: TransferLicenceParams(licenceID: licenceID, newAssignee: newAssignee)
        )
    }

    // MARK: - Family 8: approvals and audit (data-model.md §7.9)

    /// List a Click's pending opt-ins for the admin approval queue. Admin-gated.
    /// `outlierFlag` is a server-side placeholder — outlier scoring is on-device.
    func getPendingApprovals(clickID: UUID) async throws -> [PendingApprovalRow] {
        try await callTable("get_pending_approvals", params: FetchClickParams(clickID: clickID))
    }

    /// The SERVER-BLIND owed-approval counts per Click the caller ADMINS (drill-down notifications
    /// design §5.2). No params: the caller is the authenticated session, and the RPC restricts rows to
    /// Clicks where the caller `is_admin`. Returns ONE row per admin Click carrying its `pending_admits`
    /// + `pending_approvals` counts — NUMBERS ONLY, never a name, person id, or biometric. The names
    /// behind the counts are decrypted on-device later, during the drill-down (`list_pending_members` /
    /// `get_pending_approvals`), not here. The client sums the rows for the My Clicks button's total badge
    /// and keeps the per-Click breakdown to badge each admin Click. A no-parameter table-returning RPC.
    func myActionableCounts() async throws -> [ActionableCountRow] {
        try await callTableNoParams("my_actionable_counts")
    }

    /// Approve many opt-ins in one batch (all must be in Clicks the caller admins; a
    /// foreign one aborts the whole batch). Returns the count approved.
    @discardableResult
    func bulkApprove(optinIDs: [UUID]) async throws -> Int {
        try await callReturning("bulk_approve", params: BulkApproveParams(optinIDs: optinIDs))
    }

    /// Reject many opt-ins in one batch. Returns the count rejected.
    @discardableResult
    func bulkReject(optinIDs: [UUID], reason: String? = nil) async throws -> Int {
        try await callReturning("bulk_reject", params: BulkRejectParams(optinIDs: optinIDs, reason: reason))
    }

    /// Fetch a Click's audit feed (plaintext metadata only) with optional filters.
    /// Admin-gated. A table-returning RPC.
    func fetchAuditLog(clickID: UUID, filters: AuditLogFilters = AuditLogFilters()) async throws -> [AuditLogRow] {
        try await callTable("fetch_audit_log", params: FetchAuditLogParams(clickID: clickID, filters: filters))
    }

    // NOTE: exportClickConsentCSV was removed (migration 0032). The
    // export_click_consent_csv RPC assembled a consent CSV server-side from the
    // now-placeholder person.display_name and the door-closed consent_ref — the
    // last server-side plaintext-PII read — and was never called from any view.
    // A correct consent export is client-assembled from decrypted name ciphertext
    // + consent metadata, part of the deferred encrypted-consent-record slice
    // (data-model.md §9.5).

    // MARK: - RPC plumbing

    /// Total attempts per RPC when a transient failure is retryable (1 initial + 2 retries).
    private static let maxAttempts = 3
    /// Base backoff between retries, doubled each attempt (100ms, then 200ms). Short: a live user is
    /// waiting on the call, so we recover from a blip without stalling the UI perceptibly.
    private static let retryBaseDelayNanos: UInt64 = 100_000_000
    /// Hard per-attempt cap so a stalled socket can never hang an RPC (and its UI) indefinitely. The
    /// SDK's `SupabaseClient` is built with URLSession defaults (no explicit request timeout), so this
    /// is the app-level guarantee the finding (#451) asked for. 15s comfortably covers a healthy call.
    private static let perAttemptTimeoutNanos: UInt64 = 15_000_000_000

    /// Run an RPC `body`, and on failure rethrow the underlying error wrapped in an `RpcError` that names
    /// the RPC. The success path is untouched — `body`'s value is returned byte-for-byte; only the error
    /// case gains context, so a caller (and a crash report) can tell WHICH RPC failed instead of seeing a
    /// bare, indistinguishable PostgREST/decoding error.
    ///
    /// When `retryable` is `true`, a TRANSIENT failure (a network blip, a Supabase 503 under load, or the
    /// per-attempt timeout below) is retried up to `maxAttempts` with exponential backoff, so a momentary
    /// hiccup that a caller could survive doesn't surface as a permanent user-facing error (#451). A
    /// PERMANENT failure (an RLS/constraint rejection, a 4xx, a decode error) is never retried — the RPC
    /// ran and gave a definitive answer, so retrying only wastes time and, for a write, risks a double
    /// apply. Reads pass `retryable: true`; the void-write helpers default to `false` because a POST that
    /// fails mid-flight may already have committed server-side — retrying a non-idempotent mutation blindly
    /// is the exact hazard the finding warned against. A caller that knows its write is idempotent opts in.
    ///
    /// Every attempt is bounded by `perAttemptTimeoutNanos` (a stalled socket throws `timedOut`, which is
    /// itself transient and so retried when `retryable`), because the underlying SDK enforces no app-level
    /// request timeout of its own.
    private func wrappingRpcErrors<R>(
        _ name: String,
        retryable: Bool = false,
        _ body: @escaping @Sendable () async throws -> R
    ) async throws -> R where R: Sendable {
        var lastError: Error?
        let attempts = retryable ? Self.maxAttempts : 1
        for attempt in 0..<attempts {
            do {
                return try await Self.withTimeout(Self.perAttemptTimeoutNanos, body)
            } catch let error as RpcError {
                // Already annotated (e.g. a nested helper) — don't double-wrap, and don't retry
                // (annotation happens after our own classification, so this is a foreign wrap).
                throw error
            } catch {
                lastError = error
                let isLastAttempt = attempt == attempts - 1
                guard retryable, !isLastAttempt, Self.isTransient(error) else {
                    throw RpcError(rpc: name, underlying: error)
                }
                Self.log.notice(
                    "RPC \(name, privacy: .public) transient failure (attempt \(attempt + 1, privacy: .public)/\(attempts, privacy: .public)); retrying: \(String(describing: error), privacy: .public)")
                let delay = Self.retryBaseDelayNanos << attempt
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        // Unreachable in practice (the loop throws on the last attempt), but keeps the compiler happy and
        // fails loud rather than silently returning a bogus value.
        throw RpcError(rpc: name, underlying: lastError ?? URLError(.unknown))
    }

    /// Classify a thrown error as TRANSIENT (worth a retry) using the SDK's STRUCTURED error types — never
    /// string-matching an error's description (cf. #526's fragility). Transient means the request could
    /// plausibly succeed on a retry moments later: a URLSession-level connectivity blip / timeout, or a
    /// Supabase 5xx (`HTTPError`) which is a server-side "try again" (503/520 under load). Everything else —
    /// a `PostgrestError` (the RPC ran and rejected: RLS, constraint, bad input), a 4xx, a decode error — is
    /// PERMANENT: retrying cannot change the outcome.
    private static func isTransient(_ error: Error) -> Bool {
        // Supabase 5xx: the server reached us and asked us to retry (503 Service Unavailable / 520). We read
        // the status STRUCTURALLY off the typed `HTTPError`, not from its stringified description.
        if let http = error as? HTTPError {
            return (500...599).contains(http.response.statusCode)
        }
        // A decoded `PostgrestError` means PostgREST ran the RPC and returned a definitive error body
        // (RLS 42501, a constraint, bad input) — never transient.
        if error is PostgrestError { return false }
        // URLSession-level connectivity failures, recursing through wraps (an `RpcError.underlying`, or an
        // `NSUnderlyingErrorKey` chain), mirroring `NotifKeyCacheRefresher.isTransientURLSessionError`.
        return isTransientURLError(error)
    }

    /// URLSession-level transient classification, following wrap chains. A timeout, a dropped connection, or
    /// a not-connected state can all clear on a retry a moment later.
    private static func isTransientURLError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain,
           ns.code == NSURLErrorTimedOut
               || ns.code == NSURLErrorNetworkConnectionLost
               || ns.code == NSURLErrorNotConnectedToInternet
               || ns.code == NSURLErrorCannotConnectToHost
               || ns.code == NSURLErrorDNSLookupFailed {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error, isTransientURLError(underlying) {
            return true
        }
        if let rpc = error as? RpcError, isTransientURLError(rpc.underlying) {
            return true
        }
        return false
    }

    /// Race `body` against a `Task.sleep(nanoseconds:)` so a single attempt can never outlast
    /// `timeoutNanos`. On timeout the body task is cancelled and `URLError(.timedOut)` is thrown (itself
    /// classified transient by `isTransient`, so a retryable call gets another attempt). The body runs to
    /// completion on the happy path; the sleep task is cancelled the moment it does.
    private static func withTimeout<R: Sendable>(
        _ timeoutNanos: UInt64,
        _ body: @escaping @Sendable () async throws -> R
    ) async throws -> R {
        try await withThrowingTaskGroup(of: R.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanos)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            // The first task to finish wins; `next()` rethrows its error (body failure or the timeout).
            guard let result = try await group.next() else { throw URLError(.timedOut) }
            return result
        }
    }

    /// Call an RPC that returns a scalar value (uuid / text), decoding it. Reads are idempotent, so a
    /// transient failure is retried (#451).
    private func callReturning<P: Encodable & Sendable, R: Decodable & Sendable>(
        _ name: String,
        params: P
    ) async throws -> R {
        try await wrappingRpcErrors(name, retryable: true) { [client] in
            try await client.rpc(name, params: params).execute().value
        }
    }

    /// Call a no-parameter RPC that returns a decoded value (e.g. `export_my_data`). Read — retried.
    private func callReturningNoParams<R: Decodable & Sendable>(_ name: String) async throws -> R {
        try await wrappingRpcErrors(name, retryable: true) { [client] in
            try await client.rpc(name).execute().value
        }
    }

    /// Call an RPC that returns `void`. We `.execute()` and discard the (empty) result. NOT retried by
    /// default: a mid-flight POST failure may already have committed server-side, so retrying a
    /// non-idempotent mutation blindly could double-apply (#451). The transient error still surfaces
    /// wrapped in `RpcError`; a caller/retry higher up decides.
    private func callVoid<P: Encodable & Sendable>(_ name: String, params: P) async throws {
        try await wrappingRpcErrors(name) { [client] in
            _ = try await client.rpc(name, params: params).execute()
        }
    }

    /// Call a no-parameter RPC that returns `void`. Not retried by default (see `callVoid`).
    private func callVoidNoParams(_ name: String) async throws {
        try await wrappingRpcErrors(name) { [client] in
            _ = try await client.rpc(name).execute()
        }
    }

    /// Call a table-returning RPC, decoding the rows into `[R]`. Read — retried.
    private func callTable<P: Encodable & Sendable, R: Decodable & Sendable>(
        _ name: String,
        params: P
    ) async throws -> [R] {
        try await wrappingRpcErrors(name, retryable: true) { [client] in
            try await client.rpc(name, params: params).execute().value
        }
    }

    /// Call a no-parameter table-returning RPC (e.g. `list_my_clicks`), decoding the rows. Read — retried.
    private func callTableNoParams<R: Decodable & Sendable>(_ name: String) async throws -> [R] {
        try await wrappingRpcErrors(name, retryable: true) { [client] in
            try await client.rpc(name).execute().value
        }
    }
}

// MARK: - RpcError

private struct EmptyHubRevisionResponse: Error {}

/// An error from a backend RPC call, annotated with the failing RPC's name.
///
/// `ApiClient`'s plumbing rethrows the raw Supabase/PostgREST/decoding error wrapped in this type so a
/// caller — and an Apple-native crash report (CLAUDE.md: no third-party crash reporters) — can tell WHICH
/// RPC failed. The original error is preserved in `underlying`, so a caller that needs the specific
/// failure can still match on `error.underlying`.
struct RpcError: Error {
    /// The name of the `SECURITY DEFINER` RPC that failed (e.g. `"create_account"`).
    let rpc: String
    /// The raw error the Supabase client threw (a PostgREST error, a decoding error, a transport error…).
    let underlying: Error
}

extension RpcError: CustomStringConvertible {
    var description: String { "RPC \(rpc) failed: \(underlying)" }
}

extension RpcError: LocalizedError {
    var errorDescription: String? {
        (underlying as? LocalizedError)?.errorDescription ?? "RPC \(rpc) failed: \(underlying.localizedDescription)"
    }
}

// MARK: - WorldApi seam (PROTOCOL.md §2 / §2.1, ADR-0051)

/// `ApiClient` already implements `getWorldID`, so this conformance adds nothing to its behaviour —
/// it exists so `WorldResolver` can be unit-tested against a fake. The protocol itself is declared
/// beside the resolver in `Crypto/World.swift`.
extension ApiClient: WorldApi {}

// MARK: - ClicksReadApi seam (Plan 2)

/// The narrow read surface `ClicksListModel` depends on — exactly the one family-3 read it
/// needs — so the model is unit-testable with a fake instead of a live `SupabaseClient`
/// (mirrors `ClickProvisioningApi` / `AccountProvisioningApi`). `ApiClient` already implements
/// `listMyClicks`, so the conformance adds nothing to its behaviour.
protocol ClicksReadApi: Sendable {
    func listMyClicks() async throws -> [MyClickRow]
}

extension ApiClient: ClicksReadApi {}

/// Hub-bundle revision read for offline sync (migration 0070 / docs/protocol/clicks-hub-offline-sync.md).
protocol ClicksHubRevisionApi: Sendable {
    func getMyClicksHubRevision() async throws -> ClicksHubRevisionRow
}

extension ApiClient: ClicksHubRevisionApi {}

// MARK: - ActionableCountsApi seam (drill-down notifications design §5.2)

/// The narrow read surface the My Clicks hub depends on for the owed-approval badges — exactly the one
/// server-blind family-8 read (`my_actionable_counts`) that returns per-admin-Click pending counts — so
/// the hub model is unit-testable with a fake instead of a live `SupabaseClient` (mirrors
/// `ClicksReadApi`). `ApiClient` already implements `myActionableCounts`, so the conformance adds nothing.
protocol ActionableCountsApi: Sendable {
    func myActionableCounts() async throws -> [ActionableCountRow]
}

extension ApiClient: ActionableCountsApi {}

// MARK: - ClickNameWriteApi seam (migration 0024 — legacy Click-name member backfill)

/// The narrow write surface the legacy Click-name backfill depends on — exactly the one `update_click`
/// write that re-seals a Click's name under the group key — so `ClicksListModel` is unit-testable with
/// a fake instead of a live `SupabaseClient`. `ApiClient` already implements `updateClick`, so the
/// conformance adds nothing. Mirrors the person-name backfill, which re-seals a local-roster name and
/// writes it via `update_person`; here the legacy plaintext arrives from `list_my_clicks` (member-only)
/// because Click names have no local store.
///
/// The two migration-0134 arguments are on the requirement only because Swift protocols cannot carry
/// default argument values and the witness must match `ApiClient`'s method exactly. The backfill
/// itself never uses them: it re-seals a legacy plaintext under the group key and has nothing to say
/// about a Click's readable name, so it passes `nil` / `nil` and leaves any published name standing —
/// which is correct under ADR-0063 §3.6's precedence rule.
protocol ClickNameWriteApi: Sendable {
    func updateClick(clickID: UUID,
                     nameCiphertextBase64: String?,
                     category: ClickCategory?,
                     nameServerVisible: String?,
                     clearNameServerVisible: Bool?) async throws
}

extension ApiClient: ClickNameWriteApi {}

// MARK: - PeopleExposureReadApi seam (Clicks UX pass, items 4/5)

/// The narrow read surface the two exposure-pill view-models depend on — exactly the one family-4
/// read (migration 0018) that maps the caller's people to the real Clicks they're opted into — so the
/// models are unit-testable with a fake instead of a live `SupabaseClient` (mirrors `ClicksReadApi`).
/// `ApiClient` already implements `listMyPeopleClickExposure`, so the conformance adds nothing.
protocol PeopleExposureReadApi: Sendable {
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow]
}

extension ApiClient: PeopleExposureReadApi {}

// NB: the premises-read seam for the recognition union is `PremisesListing` (declared next to
// `BackendRosterProvider`, with its `ApiClient` conformance), so there is no separate read-api
// protocol here — the union's scope resolver depends on `PremisesListing`.

// MARK: - InvitesApi seam (Plan 3)

/// The narrow surface `JoinViewModel` depends on — the two family-3 invite RPCs it needs to
/// peek an invite and join — so the model is unit-testable with a fake instead of a live
/// `SupabaseClient` (mirrors `ClicksReadApi`). `ApiClient` already implements both methods, so
/// the conformance adds nothing to its behaviour.
protocol InvitesApi: Sendable {
    func peekInvite(token: String) async throws -> PeekInviteRow?
    func joinClick(inviteToken: String) async throws -> UUID
    /// Store the joiner's pending name (ECIES-sealed under the inviter's identity pubkey, base64) on
    /// their own pending membership (migration 0027), so the admitting admin sees who's waiting.
    /// `ApiClient` implements it; a test double can record the write.
    func setPendingName(inviteToken: String, nameCiphertextBase64: String) async throws
}

extension ApiClient: InvitesApi {}

// MARK: - MembershipAdminApi seam (admit flow)

/// The narrow admin-side membership surface the admit model depends on — exactly the two
/// family-3 RPCs (migration 0017) it needs to list pending members and flip one to active — so
/// `PendingMembersModel` is unit-testable with a fake instead of a live `SupabaseClient`
/// (mirrors `ClicksReadApi` / `InvitesApi`). The group-key DISTRIBUTION that must precede an
/// admit is NOT on this seam — it goes through `CryptoCore` (the admin's identity key lives
/// there), and the model wires the two together so admit can never run without distribution.
/// `ApiClient` already implements all three methods, so the conformance adds nothing to its behaviour.
/// `removeMember` doubles as the **reject** action for a pending member (turning the join request down
/// removes the not-yet-active membership) — it's the same admin-gated RPC the active-member list uses.
protocol MembershipAdminApi: Sendable {
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow]
    func admitMember(clickID: UUID, accountID: UUID) async throws
    func removeMember(clickID: UUID, accountID: UUID) async throws
}

extension ApiClient: MembershipAdminApi {}

// ============================================================================================
// MARK: - Biometric identity verification (slice 797-1 / issue #814, migration 0080, ADR-0045)
// ============================================================================================
//
// LOCALIZED BLOCK. Appended as one contiguous unit at the file tail so the parallel Wave-1
// slices that also edit this file conflict at most on the tail, never inside each other's methods.
// It is an extension in THIS file so it can reach `ApiClient`'s private RPC helpers.
//
// THE WHOLE SURFACE IS A RECEIPT DESK. Nothing here uploads a face, a sample, or an embedding —
// the comparison already happened on the admin's device against E2EE embeddings the server
// cannot decrypt, and the sample was zeroed the moment the decision was taken. These three RPCs
// only file and read back the metadata (ADR-0045).

extension ApiClient {

    /// File the METADATA-ONLY receipt of an on-device biometric identity verification.
    ///
    /// Call this AFTER `BiometricVerifier` has already decided — the server records a fact, it
    /// does not decide one (it holds no key and could not re-derive the comparison). Only the
    /// verdict and a COARSE confidence bucket cross; the raw cosine stays on the device.
    ///
    /// Server-gated: the caller must be an admin of `clickID` AND `personID` must be on that
    /// Click's approved recognition roster. Keyed to `personID` — the biometric identity — so
    /// the resulting status is global: one vouch counts in every Click that person appears in.
    ///
    /// Idempotent on the client-supplied `verificationID`, so a retry after a transport failure
    /// returns the same id instead of minting a second vouch.
    @discardableResult
    func recordBiometricVerification(
        verificationID: UUID,
        personID: UUID,
        clickID: UUID,
        decision: BiometricVerificationDecision,
        confidenceBucket: BiometricConfidenceBucket
    ) async throws -> UUID {
        try await callReturning(
            "record_biometric_verification",
            params: RecordBiometricVerificationParams(
                verificationID: verificationID,
                personID: personID,
                clickID: clickID,
                decision: decision,
                confidenceBucket: confidenceBucket))
    }

    /// The GLOBAL verified tick for one biometric — the badge on a roster row.
    ///
    /// Readable by the person's guardian or any active member of a Click they are opted into.
    /// Carries NO validator identity by design (the tick is global; the "who vouched" detail is
    /// admin-only — see `listBiometricVerifications`). `nil` should not occur (the RPC always
    /// returns exactly one row), so a `nil` here means an unexpected empty result rather than
    /// "not verified" — callers must treat it as unknown and fail closed, never as a green.
    func biometricVerificationStatus(personID: UUID) async throws -> BiometricVerificationStatusRow? {
        let rows: [BiometricVerificationStatusRow] = try await callTable(
            "get_biometric_verification_status",
            params: BiometricVerificationStatusParams(personID: personID))
        return rows.first
    }

    /// Every vouch on one biometric WITH the validator identity — for admins and the controller
    /// evidence view (#782). Admin-gated on `clickID`, which is the caller's ENTITLEMENT rather
    /// than a filter: the rows returned span every Click the person is in, which is what makes
    /// delegated validation visible ("her 7B teacher vouched, and it counts school-wide").
    /// Validator names resolve client-side from E2EE ciphertext; the server holds no readable name.
    func listBiometricVerifications(personID: UUID, clickID: UUID) async throws -> [BiometricVerificationRow] {
        try await callTable(
            "list_biometric_verifications",
            params: ListBiometricVerificationsParams(personID: personID, clickID: clickID))
    }
}

/// The narrow surface the biometric-verification flow depends on — exactly the three migration-0080
/// RPCs — so `BiometricVerificationService` is unit-testable with a fake instead of a live
/// `SupabaseClient` (mirrors `ClicksReadApi` / `InvitesApi` / `MembershipAdminApi`). `ApiClient`
/// already implements all three, so the conformance adds nothing to its behaviour.
protocol BiometricVerificationApi: Sendable {
    @discardableResult
    func recordBiometricVerification(
        verificationID: UUID,
        personID: UUID,
        clickID: UUID,
        decision: BiometricVerificationDecision,
        confidenceBucket: BiometricConfidenceBucket
    ) async throws -> UUID
    func biometricVerificationStatus(personID: UUID) async throws -> BiometricVerificationStatusRow?
    func listBiometricVerifications(personID: UUID, clickID: UUID) async throws -> [BiometricVerificationRow]
}

extension ApiClient: BiometricVerificationApi {}
// ===========================================================================
// MARK: - BEGIN Wave-1 #818 — school-admin verified-email read (guardian binding)
//
// Localized block (sibling slices #812/#813/#814 edit this same file — keep additions inside these
// fences). Wraps `get_click_member_verified_emails` (migration 0081 / ADR-0046 / #818,
// guardian-binding spec §5.2). The badge / match UI is slice #819 — this is the client call + types
// only; nothing here renders anything.
//
// HELD FOR FOUNDER SIGN-OFF, and the security-review focus for staging -> main. This is the ONE RPC
// in the whole surface that returns a plaintext account email: the named, disclosed exception to
// "myClick stores no contact PII" (ADR-0046, precedent ADR-0040). The server refuses unless the
// caller is an ADMIN of a SCHOOL Click, and it persists nothing. The client must hold the same line:
// show it for the admin's match, then let it go. Do NOT cache it, write it to the local store, put it
// in a log line, or send it anywhere.
// ===========================================================================

/// The narrow read surface the school-admin guardian-match view depends on — exactly the one
/// admin-gated read (migration 0081) that returns each member's verified account email plus the
/// children they guard — so the match model (#819) is unit-testable with a fake instead of a live
/// `SupabaseClient` (mirrors `ClicksReadApi` / `MembershipAdminApi`). `ApiClient` implements the
/// method, so the conformance adds nothing to its behaviour.
protocol SchoolAdminEmailReadApi: Sendable {
    func getClickMemberVerifiedEmails(clickID: UUID) async throws -> [MemberVerifiedEmailRow]
}

extension ApiClient {
    /// Read each ACTIVE member's VERIFIED account email for a SCHOOL Click, with the children they
    /// guard in it — myClick's half of the guardian binding (spec §5.2). The school matches these
    /// emails against its own enrolment records on its own side; no roster ever enters myClick and
    /// myClick sends nothing.
    ///
    /// **Hard-gated server-side, and it RAISES rather than returning an empty list** (unlike the
    /// member/roster reads, which fail soft): the caller must be an ADMIN of the Click, and the Click
    /// must be a SCHOOL Click — a non-member, a non-admin member, and an admin of a peer *or* family
    /// Click are all refused, surfacing as an `RpcError`. A refusal is a real error worth showing, not
    /// an empty state to render.
    ///
    /// `verifiedEmail` is `nil` for a member whose email is unconfirmed: the server returns verified
    /// addresses only and excludes unverified ones. Every name on the rows is E2EE ciphertext,
    /// decrypted on-device with the held group key. A table-returning RPC.
    func getClickMemberVerifiedEmails(clickID: UUID) async throws -> [MemberVerifiedEmailRow] {
        try await callTable("get_click_member_verified_emails", params: FetchClickParams(clickID: clickID))
    }
}

extension ApiClient: SchoolAdminEmailReadApi {}

// MARK: - END Wave-1 #818
// ===========================================================================
