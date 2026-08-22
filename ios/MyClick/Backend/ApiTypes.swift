import Foundation

/// Codable request/response types for the RPC surface (data-model.md §7).
///
/// Each `…Params` struct is the JSON body of one `.rpc(name, params:)` call. The
/// `CodingKeys` map Swift camelCase to the snake_case parameter names the Postgres
/// functions declare (e.g. `p_display_name`). The row types decode the columns the
/// table-returning fetch RPCs (family 6) emit.
///
/// Cryptographic payloads cross the wire as **base64 strings** of opaque bytes. The
/// RPCs `decode(…, 'base64')` them into `bytea` on the way in and `encode(…, 'base64')`
/// on the way out (0009). The protocol core owns what the bytes mean; this layer only
/// carries them. We model them as `String` (base64) here — the caller is responsible
/// for base64-encoding ciphertext before handing it in, matching the wire contract.

// MARK: - Enums mirroring the Postgres enum vocabularies

/// `public.click_category` (0001). The kind of grouping a Click is.
enum ClickCategory: String, Codable, Sendable {
    case family
    case school
    case peer
}

/// `public.membership_state` — the lifecycle of an account's membership in a Click.
/// `pending` (invited / opted-in, not yet active), `active` (a live member),
/// `left` (self-departed), `removed` (admin-removed).
enum MembershipState: String, Codable, Sendable {
    case pending, active, left, removed
}

/// `public.optin_state` (0001) — the lifecycle of a person's opt-in into a Click.
/// `pending` (a guardian asked, awaiting admin approval), `approved` (in the recognition roster),
/// `rejected` (the admin declined), `opted_out` (the guardian withdrew). Only `pending` / `approved`
/// are live *exposures* (the others are not in any Click's roster); the exposure read returns only those two.
enum OptInState: String, Codable, Sendable {
    case pending, approved, rejected, optedOut = "opted_out"
}

/// `public.age_band` (0001). Drives re-enrolment cadence; `unknown` is the default.
enum AgeBand: String, Codable, Sendable {
    case unknown
    case infant
    case child
    case teen
    case adult
}

/// `public.wrapped_under` (0002). Which key a content-key wrap is sealed under.
enum WrappedUnder: String, Codable, Sendable {
    case vaultKey = "vault_key"
    case groupKey = "group_key"
}

/// `public.subscription_provider` (0004). Where a subscription was bought.
enum SubscriptionProvider: String, Codable, Sendable {
    case appleIAP = "apple_iap"
    case web
    case invoice
}

/// APNs environment for a stored routing token. The server accepts only these values.
enum PushTokenEnvironment: String, Codable, Sendable {
    case sandbox
    case production
}

// MARK: - GeoJSON polygon (opaque-ish jsonb the premises RPCs carry)

/// A GeoJSON Polygon, the jsonb shape `premises.polygon` holds (0003 / 0008).
///
/// The server stores it verbatim — there is **no** server-side geo engine in v1;
/// point-in-polygon runs on-device (data-model.md §5.1). So this type only has to
/// round-trip the standard GeoJSON Polygon shape the client produces:
/// `{ "type": "Polygon", "coordinates": [[[lon, lat], …]] }`. The outer array is the
/// list of linear rings (first = exterior, rest = holes); each ring is a list of
/// `[longitude, latitude]` pairs.
struct GeoJSONPolygon: Codable, Sendable, Equatable {
    /// Always `"Polygon"` for this type; fixed so callers can't mis-tag the geometry.
    var type: String
    /// Rings of `[longitude, latitude]` coordinate pairs (exterior ring first).
    var coordinates: [[[Double]]]

    init(coordinates: [[[Double]]]) {
        self.type = "Polygon"
        self.coordinates = coordinates
    }
}

// MARK: - Family 1: Account and identity

struct CreateAccountParams: Encodable, Sendable {
    /// The auth provider's reference for this account (e.g. the email). Stored as
    /// `account.auth_ref`; the account id itself is `auth.uid()`, set server-side.
    var authRef: String
    /// The account's Secure Enclave identity public key, base64. Optional — a device
    /// can publish it later via `publishIdentityKey`.
    var identityPubkeyBase64: String?

    enum CodingKeys: String, CodingKey {
        case authRef = "p_auth_ref"
        case identityPubkeyBase64 = "p_identity_pubkey"
    }

    /// `p_identity_pubkey` is `bytea`; PostgREST accepts base64 text for a `bytea`
    /// parameter only when explicitly typed. We send it as the base64 string the RPC's
    /// `bytea` arg coerces. Encoded as a plain string (or null).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(authRef, forKey: .authRef)
        try c.encodeIfPresent(identityPubkeyBase64, forKey: .identityPubkeyBase64)
    }
}

struct PublishIdentityKeyParams: Encodable, Sendable {
    /// The Secure Enclave public key, base64.
    var pubkeyBase64: String

    enum CodingKeys: String, CodingKey {
        case pubkeyBase64 = "p_pubkey"
    }
}

struct UpsertPushTokenParams: Encodable, Sendable {
    /// The APNs device token as lowercase hex. It is routing only, not content.
    var tokenHex: String
    var environment: PushTokenEnvironment
    var bundleID: String
    var platform: String = "ios"

    enum CodingKeys: String, CodingKey {
        case tokenHex = "p_token_hex"
        case environment = "p_environment"
        case bundleID = "p_bundle_id"
        case platform = "p_platform"
    }
}

enum LiveActivityPushTokenRole: String, Codable, Sendable {
    case pushToStart = "push_to_start"
    case update = "update"
}

struct UpsertLiveActivityPushTokenParams: Encodable, Sendable {
    var tokenHex: String
    var environment: PushTokenEnvironment
    var bundleID: String
    var tokenRole: LiveActivityPushTokenRole
    var clickID: UUID?
    var activityID: String?
    var platform: String = "ios"

    enum CodingKeys: String, CodingKey {
        case tokenHex = "p_token_hex"
        case environment = "p_environment"
        case bundleID = "p_bundle_id"
        case tokenRole = "p_token_role"
        case clickID = "p_click_id"
        case activityID = "p_activity_id"
        case platform = "p_platform"
    }
}

// MARK: - Family 2: Person and enrolment

struct CreatePersonParams: Encodable, Sendable {
    /// The CLIENT-SUPPLIED person id (the phone owns the id — see migration 0013). The
    /// idempotent RPC creates the person at this id on first call and no-ops on a guardian
    /// retry, so the returned id always equals this one. This is what makes the enrolment
    /// write resumable and retry-safe (no duplicate person on retry).
    var id: UUID
    /// The display name as BASE64 CIPHERTEXT — AES-256-GCM sealed under the person's content key
    /// (E2EE at rest, migration 0020). The RPC decodes it in-SQL into `display_name_ciphertext`;
    /// the server stores only ciphertext and never sees a readable name. It is `text` base64 (NOT
    /// a raw bytea param), per the bytea/base64 gotcha: a bytea param would store the base64
    /// string's bytes literally (double-encode). A plaintext name is NEVER sent.
    var displayNameCiphertextBase64: String
    /// Distinguishes the holder's own face from a dependent's. Defaults to `false`.
    var isSelf: Bool
    /// The age band as BASE64 CIPHERTEXT — AES-256-GCM sealed under the person's content key (the
    /// SAME key as the name; E2EE at rest, migration 0025). The RPC decodes it in-SQL into
    /// `age_band_ciphertext`; the server stores only ciphertext and never sees a readable age band.
    /// It is `text` base64 (NOT a raw bytea param), per the bytea/base64 gotcha. `nil` is allowed
    /// (the age band is unset); a plaintext age-band enum is NEVER sent.
    var ageBandCiphertextBase64: String?

    // MARK: #813 — structured name (migration 0079)
    /// The person's FIRST NAME as BASE64 CIPHERTEXT — AES-256-GCM sealed under the SAME content key as
    /// the display name and age band (migration 0079), so the audience is identical. `text` base64,
    /// decoded in-SQL — never a raw bytea param (the double-encode trap). `nil` OMITS the key entirely
    /// (the synthesized `Encodable` emits `encodeIfPresent` for optionals), so the RPC falls back to its
    /// default and the row simply carries no structured name yet. A plaintext name is NEVER sent.
    var firstNameCiphertextBase64: String?
    /// The person's SURNAME as BASE64 CIPHERTEXT, sealed under the SAME content key (migration 0079).
    /// `nil` is legitimate, not an error: a surname is OPTIONAL at family capture and required only where
    /// it is earned — when a person enters a verification-required school Click (a later slice).
    var surnameCiphertextBase64: String?

    enum CodingKeys: String, CodingKey {
        case id = "p_id"
        case displayNameCiphertextBase64 = "p_display_name_ciphertext"
        case isSelf = "p_is_self"
        case ageBandCiphertextBase64 = "p_age_band_ciphertext"
        // #813
        case firstNameCiphertextBase64 = "p_first_name_ciphertext"
        case surnameCiphertextBase64 = "p_surname_ciphertext"
    }

    init(id: UUID,
         displayNameCiphertextBase64: String,
         isSelf: Bool = false,
         ageBandCiphertextBase64: String? = nil,
         // #813 — trailing + defaulted, so every existing call site compiles unchanged.
         firstNameCiphertextBase64: String? = nil,
         surnameCiphertextBase64: String? = nil) {
        self.id = id
        self.displayNameCiphertextBase64 = displayNameCiphertextBase64
        self.isSelf = isSelf
        self.ageBandCiphertextBase64 = ageBandCiphertextBase64
        self.firstNameCiphertextBase64 = firstNameCiphertextBase64
        self.surnameCiphertextBase64 = surnameCiphertextBase64
    }
}

struct ReenrollPersonParams: Encodable, Sendable {
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
    }
}

/// One element of `enrol_person`'s `p_embeddings[]` jsonb array (migration 0036): a sealed
/// template ciphertext (base64) for a slot. Travels inside the jsonb array so the opaque bytea
/// rides base64 in the structure (the put_content_key_wraps / distribute_group_key pattern); the
/// RPC decodes each `ciphertext` in-SQL. A plaintext template is NEVER sent.
struct EnrolEmbedding: Encodable, Sendable {
    /// 0..63 — which of the person's template slots this ciphertext fills.
    var templateIndex: Int
    /// The encrypted template, base64.
    var ciphertextBase64: String

    enum CodingKeys: String, CodingKey {
        case templateIndex = "template_index"
        case ciphertextBase64 = "ciphertext"
    }
}

/// Params for `enrol_person` (migration 0036) — the ATOMIC self-family enrolment commit, one
/// transactional RPC standing in for the old create_person → store_embedding × N →
/// put_content_key_wraps[vault] → opt_in_person → approve_optin → put_content_key_wraps[group]
/// sequence. Every sensitive payload crosses as ciphertext or an opaque wrap (E2EE / server-blind):
/// the name + age band as base64 ciphertext sealed under the person's content key (0020/0025), each
/// embedding as base64 ciphertext, and the content key ONLY as the two wraps (vault + group). The
/// phone owns the person id (0013), so the returned id always equals `id` and a retry is idempotent.
struct EnrolPersonParams: Encodable, Sendable {
    /// The CLIENT-SUPPLIED person id (the phone owns the id, 0013). Idempotent on a retry.
    var id: UUID
    /// The display name as BASE64 CIPHERTEXT, sealed under the person's content key (0020). `text`
    /// base64 (not a raw bytea param — the bytea/base64 gotcha); decoded in-SQL. Never plaintext.
    var displayNameCiphertextBase64: String
    /// The age band as BASE64 CIPHERTEXT, sealed under the SAME content key (0025). `nil` = unset.
    var ageBandCiphertextBase64: String?
    /// Distinguishes the holder's own face from a dependent's.
    var isSelf: Bool
    /// The target (own family) Click — the enrol opts the person into this Click (and the caller
    /// must be its admin, the self-family inline-auto-approve gate).
    var clickID: UUID
    /// The held Click group-key version the group wrap is sealed under (server checks it belongs to
    /// `clickID`). Computed device-side BEFORE the call so a missing key leaves nothing written.
    var groupKeyVersionID: UUID
    /// Every sealed template ciphertext, base64, as a jsonb array.
    var embeddings: [EnrolEmbedding]
    /// The content key wrapped under the owner's vault key (owner-private self-access), base64.
    var vaultWrappedContentKeyBase64: String
    /// The SAME content key wrapped under the Click group-key version, base64 — so a member
    /// (here, self) decrypts the person through the Click group key.
    var groupWrappedContentKeyBase64: String
    /// The MobileFaceNet model version stamped on each stored template.
    var modelVersion: String

    // MARK: #813 — structured name, captured HERE (migration 0079)
    /// The person's FIRST NAME as BASE64 CIPHERTEXT, sealed under the SAME content key — and at the SAME
    /// instant — as the templates, display name, and age band (`CryptoCore.sealEnrolment`), so the
    /// audience is guaranteed identical. THIS RPC IS THE FAMILY CAPTURE POINT: the structured name is
    /// born here and every Click the child later joins INHERITS this one person row.
    ///
    /// Defaulted to `nil` so the property stays trailing in the synthesized memberwise init and existing
    /// construction sites compile unchanged. On the server a `nil` on a RESUME is coalesced, never
    /// replaced — a biometrics-only re-sync can't wipe a captured surname.
    var firstNameCiphertextBase64: String? = nil
    /// The person's SURNAME as BASE64 CIPHERTEXT, sealed under the SAME content key (migration 0079).
    /// `nil` is legitimate: the surname is OPTIONAL at family capture.
    var surnameCiphertextBase64: String? = nil

    enum CodingKeys: String, CodingKey {
        case id = "p_person_id"
        case displayNameCiphertextBase64 = "p_display_name_ciphertext"
        case ageBandCiphertextBase64 = "p_age_band_ciphertext"
        case isSelf = "p_is_self"
        case clickID = "p_click_id"
        case groupKeyVersionID = "p_group_key_version_id"
        case embeddings = "p_embeddings"
        case vaultWrappedContentKeyBase64 = "p_vault_wrapped_content_key"
        case groupWrappedContentKeyBase64 = "p_group_wrapped_content_key"
        case modelVersion = "p_model_version"
        // #813
        case firstNameCiphertextBase64 = "p_first_name_ciphertext"
        case surnameCiphertextBase64 = "p_surname_ciphertext"
    }
}

// MARK: - Family 3: Click and membership

struct CreateClickParams: Encodable, Sendable {
    /// The Click name as BASE64 CIPHERTEXT — AES-256-GCM sealed under the Click's group key (E2EE at
    /// rest, migration 0023). The RPC decodes it in-SQL into `name_ciphertext`; the server stores only
    /// ciphertext and never sees a readable Click name. It is `text` base64 (NOT a raw bytea param),
    /// per the bytea/base64 gotcha. A plaintext Click name is NEVER sent.
    var nameCiphertextBase64: String
    var category: ClickCategory
    /// The Click's IMMUTABLE purpose set (migration 0078 / consent-purposes-spec §5.3) — declared at
    /// creation and locked for the life of the Click; there is no mutate path, so a Click that ships
    /// with an empty set can never gain one. EMPTY is allowed and is the norm today: the family
    /// auto-create never declares purposes (§5.4), and the user-facing purposes screen is a later
    /// slice (#817). The RPC also defaults `p_purposes` to `'{}'`, so an empty array and an omitted
    /// argument mean the same thing. Defaulted here so the synthesized memberwise init keeps its
    /// existing two-argument call shape.
    var purposes: [ClickPurpose] = []
    /// The Click's name IN READABLE FORM (migration 0134, ADR-0063 Decision 1) — the founder's
    /// 2026-08-18 decision that a Click's name may be readable by the server. `nil` (the default, and
    /// what every existing caller sends) means this Click has NO server-visible name, which is the
    /// state of every Click in existence; the RPC defaults the argument to null, so omitting it and
    /// passing nil mean the same thing. A BLANK string is refused by the RPC rather than stored or
    /// trimmed — "" and nil are different facts about a Click and the write is where they stop being
    /// confusable, so send nil, never "".
    ///
    /// This does NOT replace `nameCiphertextBase64`, which stays REQUIRED: `create_click` still
    /// refuses to mint a Click without a sealed name (ADR-0063 §3.6 — "it should keep refusing"), so
    /// every phone-created Click is sealed whether or not it also publishes a readable name. Where a
    /// readable name exists it is the Click's name by precedence; where none exists the sealed name
    /// is.
    var nameServerVisible: String? = nil

    enum CodingKeys: String, CodingKey {
        case nameCiphertextBase64 = "p_name_ciphertext"
        case category = "p_category"
        case purposes = "p_purposes"
        case nameServerVisible = "p_name_server_visible"
    }
}

// MARK: - Click purpose set (migration 0078 / #780 slice 780-1, issue #812)
//
// One contiguous block, so the parallel Wave-1 slices editing this same file have a single region to
// reconcile. The purposes UI (the creation screen + the About pills) is a LATER slice (#817); this is
// the wire vocabulary + the read-back row only.

/// `public.click_purpose_kind` (migration 0078) — the FIXED, organisation-agnostic vocabulary of
/// publication purposes a Click may declare AT CREATION (consent-purposes-spec §5.1). myClick ships
/// exactly this one vocabulary (never admin-authored), so a purpose means the same thing everywhere.
///
/// The four are **independent**, not a nested ladder. A *channel* (a newsletter, a website, a
/// newspaper) is an example *inside* a purpose, never a purpose itself: the same newsletter is
/// internal if it goes only to members and public if it is posted openly — so **reach** is the unit.
///
/// The dividing line that matters is ``groupStream`` (stays inside myClick's Stream, under our
/// control) vs the three EXPORT purposes (``internalPublication`` / ``public`` / ``external``), each
/// of which LEAVES as a file — the develop/export leak boundary.
///
/// Raw values mirror the Postgres enum tokens EXACTLY. They are opaque, server-blind ids: the server
/// never stores or returns a readable purpose name, and human names resolve only on an entitled
/// device.
enum ClickPurpose: String, Codable, CaseIterable, Sendable {
    /// Photos appear in the group's in-app Stream; members view them in the app. Stays inside myClick.
    /// The one purpose that maps onto the `optin.distribute` opt-in rather than onto recognition.
    case groupStream = "group_stream"
    /// Class booklets, newsletters, printed photos — for inside the group. Leaves as a file.
    case internalPublication = "internal_publication"
    /// The group's public website and social accounts; anyone can see it. Leaves as a file. Public
    /// disclosure of a child — always requires specific consent, never defaulted on.
    /// Backticked because `public` is a Swift keyword; the raw value is the DB token.
    case `public` = "public"
    /// Handed to press, sponsors, or partners who republish it. Leaves as a file. Public disclosure —
    /// always requires specific consent, never defaulted on.
    case external = "external"
}

/// One row of `get_click_purposes` (migration 0078) — a single declared purpose. The RPC is
/// `returns table (purpose public.click_purpose_kind)`, so the wire shape is the house table-RPC
/// shape (`[{"purpose": "group_stream"}, …]`, mirroring ``ClickMemberRow``) rather than a bare scalar
/// array. ``ApiClient/getClickPurposes(clickID:)`` flattens it to `[ClickPurpose]` for callers.
struct ClickPurposeRow: Decodable, Sendable, Equatable {
    let purpose: ClickPurpose

    enum CodingKeys: String, CodingKey {
        case purpose
    }
}

struct CreateInviteParams: Encodable, Sendable {
    var clickID: UUID
    /// When the invite token expires. `nil` lets the RPC default it (now + 7 days).
    var expiry: Date?
    /// The INVITER's display name as BASE64 CIPHERTEXT (sealed under the Click group key, migration
    /// 0027), stored on the invite so the invitee can see who invited them (they hold the group key
    /// from the link, ADR-0011). `nil` omits it (the RPC defaults the arg to null — existing 2-arg
    /// callers compile unchanged). `text` base64, decoded in-SQL; a plaintext name is NEVER sent.
    var inviterNameCiphertextBase64: String?

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case expiry = "p_expiry"
        case inviterNameCiphertextBase64 = "p_inviter_name_ciphertext"
    }

    init(clickID: UUID, expiry: Date? = nil, inviterNameCiphertextBase64: String? = nil) {
        self.clickID = clickID
        self.expiry = expiry
        self.inviterNameCiphertextBase64 = inviterNameCiphertextBase64
    }

    /// Omit nil fields so the RPC falls back to its own defaults (the 7-day expiry, no inviter name).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clickID, forKey: .clickID)
        try c.encodeIfPresent(expiry, forKey: .expiry)
        try c.encodeIfPresent(inviterNameCiphertextBase64, forKey: .inviterNameCiphertextBase64)
    }
}

struct JoinClickParams: Encodable, Sendable {
    var inviteToken: String

    enum CodingKeys: String, CodingKey {
        case inviteToken = "p_invite_token"
    }
}

// MARK: - Organisation invitation (A20)

struct OrganisationInvitationTokenParams: Encodable, Sendable {
    var invitationToken: String

    enum CodingKeys: String, CodingKey {
        case invitationToken = "p_invitation_token"
    }
}

struct OrganisationInvitationPeek: Decodable, Sendable, Equatable {
    var organisationId: UUID
    var organisationName: String
    var offeredRole: String
    var memberCount: Int

    enum CodingKeys: String, CodingKey {
        case organisationId = "organisation_id"
        case organisationName = "organisation_name"
        case offeredRole = "offered_role"
        case memberCount = "member_count"
    }
}

struct ProposeCaptureParams: Encodable, Sendable {
    var clickID: UUID
    var accountID: UUID
    /// Optional licence seat to bundle with the proposal (the billing moment).
    var licenceOffer: UUID?

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case accountID = "p_account_id"
        case licenceOffer = "p_licence_offer"
    }
}

struct AcceptCaptureParams: Encodable, Sendable {
    var clickID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
    }
}

// MARK: - Photographer role request-and-approve (migration 0058 / ADR-0025)

/// Where a member sits in the photographer request-and-approve cycle (`membership.capture_request_state`,
/// migration 0058 / 0083 / ADR-0025). The photographer role is request-and-approve, never auto-granted on
/// admission: a member asks (`requested`), an admin grants (`approved`) or turns it down (`declined`).
/// Distinct from `canCapture` — `canCapture` is the granted role; this is where the *request* stands.
///
/// **Decoded leniently — an unknown value becomes `.none`.** The `init(from:)` below is what makes that
/// true; the synthesised `Codable` conformance would THROW on a present-but-unrecognised string, and a
/// throw here fails the whole `ClickMemberRow` decode and blanks the entire members list. A device can
/// run against a server one migration AHEAD of it — 0083 adding `self_granted` is exactly that case — so
/// tolerating an unknown state is the fail-closed reading: this field is advisory UI state while
/// `canCapture` carries the authoritative grant, so an unrecognised value degrades one caption rather
/// than the surface. (A previous comment here claimed this leniency and cited `ReceiveScope` as
/// precedent; neither was true — `ReceiveScope` decodes strictly and still does.)
enum CaptureRequestState: String, Codable, Hashable, Sendable {
    /// No outstanding request — the default for every membership.
    case none
    /// The member asked to be a photographer; awaiting an admin's decision.
    case requested
    /// An admin approved a member's request; `canCapture` is now true.
    case approved
    /// An admin turned the request down; the member may request again.
    case declined
    /// The role was taken WITHOUT A VERIFIABLE SECOND PARTY; `canCapture` is now true. Two producers:
    /// an ADMIN granting it to their OWN membership in one act (migration 0083 / ADR-0025 §6), and the
    /// parked billing accept path (`accept_capture`, migration 0101), which has no durable proposal
    /// record to point at — `propose_capture` writes nothing to the membership, so accept cannot
    /// substantiate that any admin ever proposed anything. Deliberately distinct from `.approved`:
    /// `.approved` means *a member asked and an admin said yes*, and neither of these is that. Keeping
    /// the two apart is what lets a school's audit trail tell an unwitnessed grant from a
    /// peer-reviewed one.
    case selfGranted = "self_granted"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CaptureRequestState(rawValue: raw) ?? .none
    }
}

/// `request_capture(p_click_id)` — the MEMBER asks to become a photographer (migration 0058
/// / ADR-0025). Self-scoped server-side (the caller is the subject); does NOT flip `can_capture` — only
/// an admin's approval does.
struct RequestCaptureParams: Encodable, Sendable {
    var clickID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
    }
}

/// `approve_capture(p_click_id, p_account_id)` — an ADMIN grants the photographer role to a
/// member who requested it (migration 0058 / ADR-0025). Admin-gated; flips `can_capture = true`. Also
/// the shape of `decline_capture` (admin turns the request down without granting).
struct CaptureDecisionParams: Encodable, Sendable {
    var clickID: UUID
    var accountID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case accountID = "p_account_id"
    }
}

/// One row of `list_pending_capture_requests(click_id)` (migration 0058 / ADR-0025) — an ACTIVE
/// member of a Click with an OUTSTANDING photographer request, for the admin's approve/decline queue.
/// Admin-gated server-side: a non-admin caller gets an empty result. The member name is BASE64
/// CIPHERTEXT (sealed under the Click group key, migration 0027); the admin co-member decrypts it
/// on-device. A `nil` ciphertext (name not set) drives the id-stub placeholder fallback. `Identifiable`
/// via `accountID` so a row drops straight into a `ForEach`.
struct CaptureRequestRow: Decodable, Sendable, Identifiable, Equatable {
    /// The member asking to be a photographer (the approve/decline target).
    let accountID: UUID
    /// The member's display name as BASE64 CIPHERTEXT (sealed under the Click group key, migration
    /// 0027), or `nil` if not set. A co-member (the admin) decrypts it client-side with the held key.
    let memberNameCiphertextBase64: String?
    /// Monotonic stamp bumped on each `set_member_name` write — lets a reader prefer the newest re-seal.
    let memberNameVersion: Int?

    var id: UUID { accountID }

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case memberNameCiphertextBase64 = "member_name_ciphertext"
        case memberNameVersion = "member_name_version"
    }
}

// MARK: - Server-blind account display names (migration 0027)

/// `set_my_display_name(p_name_ciphertext_b64)` — the SELF name (sealed under the account vault key,
/// migration 0027). Base64 ciphertext, decoded in-SQL; a plaintext name is NEVER sent.
struct SetMyDisplayNameParams: Encodable, Sendable {
    /// The account's display name as BASE64 CIPHERTEXT, sealed under the account vault key.
    var nameCiphertextBase64: String

    // MARK: #813 — the ACCOUNT's structured name (migration 0079)
    /// The account holder's FIRST NAME as BASE64 CIPHERTEXT, sealed under the SAME account VAULT key as
    /// the display name (migration 0079). Defaulted `nil` so the property stays trailing in the
    /// synthesized memberwise init and existing construction sites compile unchanged; a `nil` omits the
    /// key, and the RPC's partial-update convention leaves the stored field untouched.
    ///
    /// NOTE the audience: the vault key is the SELF/cross-device view, so this is NOT readable by a Click
    /// admin. The admin-visible member name is `membership.member_name_ciphertext` (group-key sealed,
    /// migration 0027), which #813 deliberately leaves as a single blob — restructuring it belongs to the
    /// school admin-match slices (#818/#819).
    var firstNameCiphertextBase64: String? = nil
    /// The account holder's SURNAME as BASE64 CIPHERTEXT, sealed under the SAME account vault key.
    var surnameCiphertextBase64: String? = nil

    enum CodingKeys: String, CodingKey {
        case nameCiphertextBase64 = "p_name_ciphertext_b64"
        // #813
        case firstNameCiphertextBase64 = "p_first_name_ciphertext_b64"
        case surnameCiphertextBase64 = "p_surname_ciphertext_b64"
    }
}

/// `set_member_name(p_click_id, p_name_ciphertext_b64)` — the CO-MEMBER name (sealed under the Click
/// group key, migration 0027). The caller's OWN member name; member-gated server-side. Base64
/// ciphertext, decoded in-SQL.
struct SetMemberNameParams: Encodable, Sendable {
    var clickID: UUID
    /// The member's display name as BASE64 CIPHERTEXT, sealed under the Click group key.
    var nameCiphertextBase64: String

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case nameCiphertextBase64 = "p_name_ciphertext_b64"
    }
}

/// `set_pending_name(p_invite_token, p_name_ciphertext_b64)` — the PENDING name (ECIES-sealed under
/// the inviter's identity pubkey, migration 0027 / ADR-0011). Set at join on the caller's own pending
/// membership; base64 ciphertext, decoded in-SQL.
struct SetPendingNameParams: Encodable, Sendable {
    var inviteToken: String
    /// The joiner's display name as BASE64 CIPHERTEXT, ECIES-sealed under the inviter's identity pubkey.
    var nameCiphertextBase64: String

    enum CodingKeys: String, CodingKey {
        case inviteToken = "p_invite_token"
        case nameCiphertextBase64 = "p_name_ciphertext_b64"
    }
}

/// One row of `list_click_members(click_id)` (migration 0027) — an ACTIVE member of a Click for the
/// member-list surface (a later UI stage). Member-gated server-side: a non-member caller gets an empty
/// result. The member name is BASE64 CIPHERTEXT (sealed under the Click group key); a co-member
/// decrypts it on-device with the held group key — the server returns no readable name. A `nil`
/// ciphertext (name not set yet) drives the id-stub placeholder fallback. `Identifiable` via
/// `accountID` so a row drops straight into a `ForEach`. (`is_biometrically_enrolled` is out of scope.)
struct ClickMemberRow: Decodable, Sendable, Identifiable, Equatable {
    let accountID: UUID
    let isAdmin: Bool
    let canCapture: Bool
    /// The member's display name as BASE64 CIPHERTEXT (sealed under the Click group key, migration
    /// 0027), or `nil` if not set yet. A co-member decrypts it client-side with the held group key.
    let memberNameCiphertextBase64: String?
    /// Monotonic stamp bumped on each `set_member_name` write — lets a reader prefer the newest
    /// re-seal. `nil` until the member first sets a name.
    let memberNameVersion: Int?
    /// This member's durable per-Click receive preference (`membership.receive_scope`, migration 0052):
    /// `off` / `mine` / `all`. DECODE-OPTIONAL with an `.off` default — the column is ABSENT from
    /// `list_click_members()` until 0052 lands, and the deployed app must keep decoding the pre-migration
    /// shape. The default `= .off` here also defaults the synthesized memberwise init's parameter, so the
    /// existing fakes/rigs/test helpers that predate it keep compiling.
    var receiveScope: ReceiveScope = .off
    /// Where this member sits in the photographer request-and-approve cycle (`capture_request_state`,
    /// migration 0058 / 0083 / ADR-0025): `none` / `requested` / `approved` / `declined` / `self_granted`.
    /// DECODE-OPTIONAL with a
    /// `.none` default — the column is ABSENT from `list_click_members()` until 0058 lands, so the deployed
    /// app must keep decoding the pre-migration shape; the default also defaults the synthesized memberwise
    /// init's parameter so existing fakes/rigs/test helpers keep compiling. Distinct from `canCapture`:
    /// `canCapture` is the granted role, this is where the member's *request* for it stands.
    var captureRequestState: CaptureRequestState = .none
    /// This member's durable per-Click Stream push-poke preference (`membership.stream_notifications_enabled`,
    /// migration 0065): when false, the member still receives in-app stream content per `receiveScope` but
    /// gets no APNs pokes. DECODE-OPTIONAL with a `true` default — the column is ABSENT from
    /// `list_click_members()` until 0065 lands, so the deployed app must keep decoding the pre-migration
    /// shape; the default also defaults the synthesized memberwise init's parameter so existing fakes/rigs/
    /// test helpers keep compiling.
    var streamNotificationsEnabled: Bool = true

    var id: UUID { accountID }

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case isAdmin = "is_admin"
        case canCapture = "can_capture"
        case memberNameCiphertextBase64 = "member_name_ciphertext"
        case memberNameVersion = "member_name_version"
        case receiveScope = "receive_scope"
        case captureRequestState = "capture_request_state"
        case streamNotificationsEnabled = "stream_notifications_enabled"
    }
}

extension ClickMemberRow {
    /// Custom wire decode. The 0027 columns decode strictly; the migration-0052 `receive_scope` column
    /// decodes-OPTIONAL (default `.off`) so BOTH the pre-migration response (column absent) and the
    /// post-migration response decode without throwing. Lives in an extension so the struct keeps its
    /// synthesized memberwise initializer (the rigs/tests construct rows by member).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.accountID = try c.decode(UUID.self, forKey: .accountID)
        self.isAdmin = try c.decode(Bool.self, forKey: .isAdmin)
        self.canCapture = try c.decode(Bool.self, forKey: .canCapture)
        self.memberNameCiphertextBase64 = try c.decodeIfPresent(String.self, forKey: .memberNameCiphertextBase64)
        self.memberNameVersion = try c.decodeIfPresent(Int.self, forKey: .memberNameVersion)
        self.receiveScope = try c.decodeIfPresent(ReceiveScope.self, forKey: .receiveScope) ?? .off
        // capture_request_state is absent until migration 0058 lands; decode-optional with `.none` so
        // BOTH the pre-migration response (column absent) and the post-migration response decode cleanly.
        self.captureRequestState = try c.decodeIfPresent(CaptureRequestState.self, forKey: .captureRequestState) ?? .none
        // stream_notifications_enabled is absent until migration 0065 lands; decode-optional with `true`.
        self.streamNotificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .streamNotificationsEnabled) ?? true
    }
}

// MARK: - Family 3 row types + invite peek/revoke (table-returning click RPCs, migration 0016)

/// One row of `list_my_clicks()` (0016) — the caller's Clicks for the browse list. The
/// CodingKeys map to the BARE column names the RPC emits (no `p_` prefix), like the other
/// row types. `member_count` is a count only; a *named* roster is deferred (account-identity
/// gap, recorded for Carl). `Identifiable` via `clickID` so it drops straight into a `ForEach`.
struct MyClickRow: Decodable, Sendable, Identifiable, Equatable {
    let clickID: UUID
    /// The Click name as BASE64 CIPHERTEXT (sealed under the Click's group key, migration 0023), or
    /// `nil` for an unconverted legacy Click. A member decrypts it on-device with the held group key;
    /// the server never returns a readable Click name. When `nameNeedsBackfill` is true the surface
    /// falls back to a cached/last-good name (no server plaintext is ever sent).
    let nameCiphertextBase64: String?
    /// Derived server-side: this Click has no name ciphertext yet (a legacy plaintext Click not yet
    /// re-encrypted by a member's client). Drives the cached-name fallback + lazy backfill.
    let nameNeedsBackfill: Bool
    /// MEMBER-ONLY (migration 0024): the legacy PLAINTEXT Click name, returned ONLY for a Click that
    /// still needs backfill (no ciphertext), and ONLY because `list_my_clicks` is member-scoped. A
    /// member's client reads this one-time value, re-seals it under the held group key, and calls
    /// `update_click` — converting the legacy Click in place (the Click-name analogue of the
    /// person-name local-roster backfill). `nil` once the name is sealed, and NEVER reaches a
    /// non-member (peek_invite / exposure use a derived id-stub, never c.name). This is the path that
    /// keeps a legacy Click from being nameless forever for its members.
    let namePlaintextForBackfill: String?
    /// The Click's name IN READABLE FORM (migration 0134, ADR-0063 Decision 1), VERBATIM — the server
    /// returns this column without coalescing and so does this type. `nil` means this Click has NO
    /// server-visible name, which is every Click that existed before the migration and every Click
    /// whose admin has not published one; `""` would mean the name IS the empty string. Those are
    /// different facts — read `nameServerVisibleIsSet` rather than testing this for emptiness.
    ///
    /// PRECEDENCE (ADR-0063 §3.6): where this is set it IS the Click's name, on every surface, ahead
    /// of decrypting `nameCiphertextBase64`. `ClickNameCache.resolveNames` implements exactly that.
    ///
    /// It is NEVER resolved from `namePlaintextForBackfill`. That column is 0024's member-only
    /// re-seal handle and carries `click.name`, which for a pre-0023 Click still holds a real name
    /// typed under the promise that the server could not read it (ADR-0063 §3.5). A Click with no
    /// readable name has `nil` here even when that legacy plaintext is sitting right beside it.
    ///
    /// DECODE-OPTIONAL with a `nil` default: the column is ABSENT from `list_my_clicks()` until 0134
    /// lands, and the currently-deployed app must keep decoding the pre-migration shape.
    let nameServerVisible: String?
    /// Derived server-side: `name_server_visible is not null`. The explicit form of the nil-vs-empty
    /// distinction above, so no surface has to infer intent from an absent string. DECODE-OPTIONAL
    /// with a `false` default — absent pre-0134, which reads as "no server-visible name", the correct
    /// answer for every Click that predates the migration.
    let nameServerVisibleIsSet: Bool
    let category: ClickCategory
    let canCapture: Bool
    let isAdmin: Bool
    let state: MembershipState
    let memberCount: Int
    /// Whether this Click streams at all (`click.streaming_enabled`, migration 0052). DECODE-OPTIONAL
    /// with a `false` default: the column is ABSENT from `list_my_clicks()` until 0052 lands, and the
    /// currently-deployed app must keep decoding the pre-migration shape. A non-streaming Click reads
    /// `false`; the Streaming section's toggle seeds from it.
    let streamingEnabled: Bool
    /// The Click's stream retention window in days (`click.stream_ttl_days`, 7…90, migration 0052).
    /// DECODE-OPTIONAL with a `30` default for the same forward/backward-compatibility reason as
    /// `streamingEnabled` — absent pre-0052, populated after.
    let streamTtlDays: Int
    /// M (ADR-0027 #2, migration 0059): how many people this Click recognises IN TOTAL — the count of
    /// DISTINCT approved opt-in persons (the recognised-people roster's length). is_member-GATED on the
    /// server, so it is `nil` when the caller is NOT an active member (a pending join): "M unavailable",
    /// and the card shows N only. A plain server-blind integer (no name, no decrypt). DECODE-OPTIONAL
    /// (`decodeIfPresent`): absent from `list_my_clicks()` until 0059 lands, so the pre-migration shape
    /// still decodes (reading `nil` — the same as the non-member case, which the card already handles).
    let recognisedTotal: Int?
    /// N (ADR-0027 #2, migration 0059): how many of the recognised people in this Click are the CALLER'S
    /// OWN — the count of DISTINCT approved opt-in persons the caller guards (guardianship, auth.uid()).
    /// Guardianship-gated by construction, so always safe to return (even to a non-member guardian). A
    /// plain server-blind integer. DECODE-OPTIONAL with a `0` default for the same forward/backward-compat
    /// reason as `recognisedTotal` — absent pre-0059, populated after.
    let myRecognised: Int

    var id: UUID { clickID }

    /// Memberwise init with defaults for the post-add fields, so the existing fakes/rigs/test helpers
    /// that predate them keep compiling: `namePlaintextForBackfill` (migration 0024 — a sealed Click
    /// has no legacy plaintext to backfill) and the streaming pair (`streamingEnabled` / `streamTtlDays`,
    /// migration 0052 — default to non-streaming / 30-day). The custom `init(from:)` below owns wire
    /// decoding (decode-optional on the new columns).
    init(clickID: UUID,
         nameCiphertextBase64: String?,
         nameNeedsBackfill: Bool,
         namePlaintextForBackfill: String? = nil,
         nameServerVisible: String? = nil,
         nameServerVisibleIsSet: Bool = false,
         category: ClickCategory,
         canCapture: Bool,
         isAdmin: Bool,
         state: MembershipState,
         memberCount: Int,
         streamingEnabled: Bool = false,
         streamTtlDays: Int = 30,
         recognisedTotal: Int? = nil,
         myRecognised: Int = 0) {
        self.clickID = clickID
        self.nameCiphertextBase64 = nameCiphertextBase64
        self.nameNeedsBackfill = nameNeedsBackfill
        self.namePlaintextForBackfill = namePlaintextForBackfill
        self.nameServerVisible = nameServerVisible
        self.nameServerVisibleIsSet = nameServerVisibleIsSet
        self.category = category
        self.canCapture = canCapture
        self.isAdmin = isAdmin
        self.state = state
        self.memberCount = memberCount
        self.streamingEnabled = streamingEnabled
        self.streamTtlDays = streamTtlDays
        self.recognisedTotal = recognisedTotal
        self.myRecognised = myRecognised
    }

    enum CodingKeys: String, CodingKey {
        case clickID = "click_id"
        case nameCiphertextBase64 = "name_ciphertext"
        case nameNeedsBackfill = "name_needs_backfill"
        case namePlaintextForBackfill = "name_plaintext_for_backfill"
        case nameServerVisible = "name_server_visible"
        case nameServerVisibleIsSet = "name_server_visible_is_set"
        case category
        case canCapture = "can_capture"
        case isAdmin = "is_admin"
        case state
        case memberCount = "member_count"
        case streamingEnabled = "streaming_enabled"
        case streamTtlDays = "stream_ttl_days"
        case recognisedTotal = "recognised_total"
        case myRecognised = "my_recognised"
    }

    /// Custom wire decode. The required columns decode strictly; the migration-0052 streaming columns
    /// decode-OPTIONAL (`decodeIfPresent` with a default) so BOTH the pre-migration response (columns
    /// absent) and the post-migration response decode without throwing — the forward/backward-compat
    /// contract for shipping the app ahead of the migration.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.clickID = try c.decode(UUID.self, forKey: .clickID)
        self.nameCiphertextBase64 = try c.decodeIfPresent(String.self, forKey: .nameCiphertextBase64)
        self.nameNeedsBackfill = try c.decode(Bool.self, forKey: .nameNeedsBackfill)
        self.namePlaintextForBackfill = try c.decodeIfPresent(String.self, forKey: .namePlaintextForBackfill)
        // (0134) decode-OPTIONAL, and the empty string is NOT normalised to nil here: a column that
        // is absent (pre-migration) and a column that is SQL NULL both read nil — "this Click has no
        // server-visible name" — while `""` survives as `""`, which is a Click named the empty
        // string. Collapsing them in the client would undo exactly what the server read preserves.
        self.nameServerVisible = try c.decodeIfPresent(String.self, forKey: .nameServerVisible)
        self.nameServerVisibleIsSet = try c.decodeIfPresent(Bool.self, forKey: .nameServerVisibleIsSet) ?? false
        self.category = try c.decode(ClickCategory.self, forKey: .category)
        self.canCapture = try c.decode(Bool.self, forKey: .canCapture)
        self.isAdmin = try c.decode(Bool.self, forKey: .isAdmin)
        self.state = try c.decode(MembershipState.self, forKey: .state)
        self.memberCount = try c.decode(Int.self, forKey: .memberCount)
        self.streamingEnabled = try c.decodeIfPresent(Bool.self, forKey: .streamingEnabled) ?? false
        self.streamTtlDays = try c.decodeIfPresent(Int.self, forKey: .streamTtlDays) ?? 30
        // M is decode-OPTIONAL and stays nil for both the pre-0059 shape (column absent) AND the
        // non-member case (server returns SQL NULL) — the card treats both as "M unavailable, show N
        // only", so the two collapse to one branch. N decode-optional with a 0 default (absent pre-0059).
        self.recognisedTotal = try c.decodeIfPresent(Int.self, forKey: .recognisedTotal)
        self.myRecognised = try c.decodeIfPresent(Int.self, forKey: .myRecognised) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clickID, forKey: .clickID)
        try c.encodeIfPresent(nameCiphertextBase64, forKey: .nameCiphertextBase64)
        try c.encode(nameNeedsBackfill, forKey: .nameNeedsBackfill)
        try c.encodeIfPresent(namePlaintextForBackfill, forKey: .namePlaintextForBackfill)
        try c.encodeIfPresent(nameServerVisible, forKey: .nameServerVisible)
        try c.encode(nameServerVisibleIsSet, forKey: .nameServerVisibleIsSet)
        try c.encode(category, forKey: .category)
        try c.encode(canCapture, forKey: .canCapture)
        try c.encode(isAdmin, forKey: .isAdmin)
        try c.encode(state, forKey: .state)
        try c.encode(memberCount, forKey: .memberCount)
        try c.encode(streamingEnabled, forKey: .streamingEnabled)
        try c.encode(streamTtlDays, forKey: .streamTtlDays)
        try c.encodeIfPresent(recognisedTotal, forKey: .recognisedTotal)
        try c.encode(myRecognised, forKey: .myRecognised)
    }
}

extension MyClickRow: Encodable {}

/// One row of `get_my_clicks_hub_revision()` (0070) — opaque hub-bundle revision for offline sync.
struct ClicksHubRevisionRow: Decodable, Sendable, Equatable {
    let revision: String
    let changedAt: Date

    enum CodingKeys: String, CodingKey {
        case revision
        case changedAt = "changed_at"
    }
}

/// One row of `peek_invite(token)` (0016) — the unauthenticated preview of an invite before
/// joining (Plan 3 consumes it). Bare column names. An empty result = an invalid / expired /
/// revoked invite (the wrapper returns `nil`).
struct PeekInviteRow: Decodable, Sendable {
    let clickID: UUID
    /// The DERIVED, non-PII `Click <id-stub>` placeholder (migration 0024). The previewer is NOT a
    /// member yet — they hold no group key and are NOT entitled to the real Click name — so the preview
    /// shows this honest, id-derived handle until they join and an admin admits them (they then hold the
    /// group key and the real name resolves elsewhere). The real plaintext name is NEVER returned here
    /// (the migration-0024 leak fix), and the ciphertext is not returned either — it is useless without
    /// the group key and only widens the surface.
    let clickNamePlaceholder: String
    let clickCategory: ClickCategory
    let memberCount: Int
    /// The INVITER's display name as BASE64 CIPHERTEXT (sealed under the Click group key, migration
    /// 0027), or `nil` if the inviter attached no name. NOTE: the invite link does NOT carry the group
    /// key (it carries only the token), so a non-member previewer holds NO group key and CANNOT decrypt
    /// this — the preview deliberately ignores it. The invitee instead reads the inviter name (and Click
    /// name) from the link's own cleartext params (`InviteLinks`, server-blind). This ciphertext is
    /// retained for a post-admission / future link-payload mechanism; it is inert at preview time (see
    /// PROTOCOL.md §5 and `JoinViewModel`). Do NOT wire a preview decrypt against it — it always fails closed.
    let inviterNameCiphertextBase64: String?
    /// The INVITER's identity PUBLIC key as base64 (public by construction, migration 0027), or `nil`
    /// if the inviter has not published one. This is the joiner's WRAP TARGET: at join the joiner
    /// ECIES-seals their pending name under it (`set_pending_name`) so the admitting admin (the
    /// inviter, in beta) can read who they're admitting before the group key is shared (design §3.3).
    let inviterIdentityPubkeyBase64: String?

    /// Memberwise init with defaults for the migration-0027 fields, so existing fakes/rigs/test
    /// helpers that predate them keep compiling. The synthesized `Decodable` conformance (driven by
    /// `CodingKeys`) is unaffected — it still populates every field from the wire.
    init(clickID: UUID,
         clickNamePlaceholder: String,
         clickCategory: ClickCategory,
         memberCount: Int,
         inviterNameCiphertextBase64: String? = nil,
         inviterIdentityPubkeyBase64: String? = nil) {
        self.clickID = clickID
        self.clickNamePlaceholder = clickNamePlaceholder
        self.clickCategory = clickCategory
        self.memberCount = memberCount
        self.inviterNameCiphertextBase64 = inviterNameCiphertextBase64
        self.inviterIdentityPubkeyBase64 = inviterIdentityPubkeyBase64
    }

    enum CodingKeys: String, CodingKey {
        case clickID = "click_id"
        case clickNamePlaceholder = "click_name_placeholder"
        case clickCategory = "click_category"
        case memberCount = "member_count"
        case inviterNameCiphertextBase64 = "inviter_name_ciphertext"
        case inviterIdentityPubkeyBase64 = "inviter_identity_pubkey"
    }
}

struct PeekInviteParams: Encodable, Sendable {
    var token: String
    enum CodingKeys: String, CodingKey { case token = "p_invite_token" }
}

/// One row of `list_my_people_click_exposure()` (0018) — a single (person, real Click) exposure for
/// the caller's OWN guarded people, the data behind the two exposure-pill surfaces (Clicks UX pass
/// items 4/5). Bare column names. The read is guardianship-gated and excludes family Clicks server-side,
/// so a row always names a REAL Click one of the caller's people is opted into.
///
/// Two views slice the same flat rows: the person card groups by `personID` (a pill per Click), the
/// Click row groups by `clickID` (a pill per person). `optinState` is `.pending` or `.approved` — the
/// two live exposure states (the row maps them to "pending" / "in" copy). `iAdmin` drives the admin
/// marker on a person-card pill. `Identifiable` via a composite id so a row drops straight into a
/// `ForEach` even when one person is in several Clicks (or one Click holds several of the caller's people).
struct PersonClickExposureRow: Decodable, Sendable, Identifiable, Equatable {
    let personID: UUID
    /// The person's display name as BASE64 CIPHERTEXT (sealed under their content key, migration
    /// 0020), or `nil` for an unconverted legacy row. The read is guardianship-gated (the caller's
    /// OWN people), so the caller holds the content key and decrypts client-side; the server never
    /// returns a readable name. When `nameNeedsBackfill` is true the surface falls back to the
    /// device's LOCAL roster name (no server plaintext is ever sent).
    let personNameCiphertextBase64: String?
    /// Derived server-side: this row has no name ciphertext yet (a legacy plaintext row not yet
    /// re-encrypted by its owning client). Drives the local-roster name fallback + lazy backfill.
    let nameNeedsBackfill: Bool
    let clickID: UUID
    /// The DERIVED, non-PII `Click <id-stub>` placeholder (migration 0024) — the human-readable
    /// fallback when the caller can't decrypt the Click name (they guard a person opted into it, but
    /// may not be a MEMBER of it, so may hold no group key). NEVER the real plaintext c.name (the
    /// migration-0024 leak fix); it is computed in-SQL from the already-visible click.id.
    let clickNamePlaceholder: String
    /// The Click name as BASE64 CIPHERTEXT (sealed under the Click's group key, migration 0023), or
    /// `nil` for an unconverted legacy Click. Decryptable only when the caller is a member holding the
    /// group key; otherwise the surface falls back to the placeholder (fail-closed for the name).
    let clickNameCiphertextBase64: String?
    /// Derived: the Click name has no ciphertext yet (a legacy plaintext Click).
    let clickNameNeedsBackfill: Bool
    let clickCategory: ClickCategory
    let optinState: OptInState
    let iAdmin: Bool

    // MARK: #813 — the family-captured structured name, seen from the guardian's side (migration 0079)
    /// The person's FIRST NAME as BASE64 CIPHERTEXT (migration 0079), or `nil` if no structured name was
    /// captured. This read is guardianship-gated (the caller's OWN people), so the caller holds the content
    /// key and decrypts client-side. Decode-optional (see `MyPersonRow` for the rationale).
    var firstNameCiphertextBase64: String? = nil
    /// The person's SURNAME as BASE64 CIPHERTEXT (migration 0079), or `nil` — legitimately "no surname" or
    /// "not captured yet"; disambiguate with `structuredNameNeedsBackfill`.
    var surnameCiphertextBase64: String? = nil

    /// Derived: no structured name captured yet (keys on the FIRST NAME — a missing surname is optional).
    var structuredNameNeedsBackfill: Bool { firstNameCiphertextBase64 == nil }

    /// Composite — (person, Click) is unique in the result, so this is a stable per-row id.
    var id: String { "\(personID.uuidString):\(clickID.uuidString)" }

    enum CodingKeys: String, CodingKey {
        case personID = "person_id"
        case personNameCiphertextBase64 = "person_name_ciphertext"
        case nameNeedsBackfill = "name_needs_backfill"
        case clickID = "click_id"
        case clickNamePlaceholder = "click_name_placeholder"
        case clickNameCiphertextBase64 = "click_name_ciphertext"
        case clickNameNeedsBackfill = "click_name_needs_backfill"
        case clickCategory = "click_category"
        case optinState = "optin_state"
        case iAdmin = "i_admin"
        // #813
        case firstNameCiphertextBase64 = "first_name_ciphertext"
        case surnameCiphertextBase64 = "surname_ciphertext"
    }
}

/// One row of `fetch_my_persons()` (migration 0020) — a guardian-scoped read of the caller's OWN
/// people, returning each person's display name as BASE64 CIPHERTEXT (the owner decrypts with the
/// content key recovered from their vault wrap) plus a `nameNeedsBackfill` flag. The legacy plaintext
/// name is NEVER returned over the wire — the owner-side people list decrypts the ciphertext, and for
/// an unconverted legacy row (ciphertext nil) falls back to the device's local roster name.
struct MyPersonRow: Decodable, Sendable, Identifiable, Equatable {
    let personID: UUID
    /// Base64 of the sealed display name, or `nil` for an unconverted legacy row.
    let displayNameCiphertextBase64: String?
    let isSelf: Bool
    /// The age band as BASE64 CIPHERTEXT (sealed under the person's content key, migration 0025), or
    /// `nil` for an unconverted legacy row. The owner decrypts it on-device with the content key
    /// recovered from their vault wrap; the server never returns a readable age band. When
    /// `ageBandNeedsBackfill` is true the surface falls back to `ageBandLegacy` (the owner's own datum).
    let ageBandCiphertextBase64: String?
    /// OWNER-ONLY legacy plaintext enum (migration 0025): the pre-0025 age band, returned ONLY for an
    /// unconverted legacy row (no ciphertext), and ONLY because this read is guardianship-gated (the
    /// caller's OWN people), so it is the caller's own datum to re-seal — never a leak to a
    /// non-entitled caller. `nil` once the row is converted. The client re-seals it under the content
    /// key and calls `update_person` to backfill, mirroring the Click-name member backfill.
    let ageBandLegacy: AgeBand?
    /// Derived: no name ciphertext yet → the client decrypts nothing here and uses its local roster name.
    let nameNeedsBackfill: Bool
    /// Derived: no age-band ciphertext yet → the client falls back to `ageBandLegacy` and backfills.
    let ageBandNeedsBackfill: Bool

    // MARK: #813 — structured name (migration 0079)
    /// The person's FIRST NAME as BASE64 CIPHERTEXT (sealed under their content key, migration 0079), or
    /// `nil` for a row captured before 0079 (no structured name yet). The owner decrypts it on-device with
    /// the content key recovered from their vault wrap; the server never returns a readable name.
    ///
    /// DECODE-OPTIONAL by construction: `String?` means the synthesized decoder uses `decodeIfPresent`, so
    /// BOTH the pre-0079 response (column absent) and the post-0079 one decode without throwing. `var` with
    /// a default also keeps the synthesized memberwise init's parameter defaulted, so existing fakes/tests
    /// that build rows by member keep compiling — the same discipline `distribute` uses below.
    var firstNameCiphertextBase64: String? = nil
    /// The person's SURNAME as BASE64 CIPHERTEXT (migration 0079), or `nil`. NOTE: `nil` here is ambiguous
    /// on its own — it means EITHER "captured, but this person has no surname" (legitimate; the surname is
    /// optional until a verification-required Click earns it) OR "no structured name captured yet". Use
    /// `structuredNameNeedsBackfill` to tell those apart; never treat a nil surname as an error.
    var surnameCiphertextBase64: String? = nil

    /// Derived client-side: this row has no structured name yet, so the owning client should seal a first
    /// name (and optionally a surname) from its LOCAL roster and write them via `update_person`.
    ///
    /// Keys on the FIRST NAME only — deliberately mirroring the server's `structured_name_needs_backfill`.
    /// A missing SURNAME must never trigger a backfill: it is legitimately optional at family capture.
    var structuredNameNeedsBackfill: Bool { firstNameCiphertextBase64 == nil }

    var id: UUID { personID }

    enum CodingKeys: String, CodingKey {
        case personID = "person_id"
        case displayNameCiphertextBase64 = "display_name_ciphertext"
        case isSelf = "is_self"
        case ageBandCiphertextBase64 = "age_band_ciphertext"
        case ageBandLegacy = "age_band_legacy"
        case nameNeedsBackfill = "name_needs_backfill"
        case ageBandNeedsBackfill = "age_band_needs_backfill"
        // #813
        case firstNameCiphertextBase64 = "first_name_ciphertext"
        case surnameCiphertextBase64 = "surname_ciphertext"
    }
}

struct RevokeInviteParams: Encodable, Sendable {
    var token: String
    enum CodingKeys: String, CodingKey { case token = "p_invite_token" }
}

// MARK: - Family 3 admit-gated membership (migration 0017, PROTOCOL.md §6.2)

/// One row of `list_pending_members(click_id)` (0017) — an account awaiting an admin's
/// admission to a Click (state='pending'). The CodingKeys map to the BARE column names the RPC
/// emits (no `p_` prefix), like the other row types. A *named* member is deferred (the
/// account-identity gap, recorded for Carl); the admit queue shows a short honest label built
/// from the account id. `Identifiable` via `accountID` so it drops straight into a `ForEach`.
struct PendingMemberRow: Decodable, Sendable, Identifiable, Equatable {
    /// The account awaiting admission. The admit target + the wrap target whose pubkey the
    /// admin's device fetches to distribute the group key.
    let accountID: UUID
    /// When they joined (membership created_at) — orders the admit queue oldest-first.
    let joinedAt: Date
    /// The pending member's display name as BASE64 CIPHERTEXT (ECIES-sealed under the inviter's
    /// identity pubkey, migration 0027 / ADR-0011), or `nil` if not set. The admitting admin — the
    /// inviter in beta, holding the matching identity private key — decrypts it on-device, so they
    /// see who they're admitting before the group key is shared. A `nil` ciphertext (or a different
    /// admin's key — the multi-admin gap) shows the id-stub placeholder (fail-closed, no leak).
    let pendingNameCiphertextBase64: String?

    var id: UUID { accountID }

    /// Memberwise init with a default for the migration-0027 `pendingNameCiphertextBase64` field, so
    /// existing fakes/rigs/test helpers that predate it keep compiling. The synthesized `Decodable`
    /// conformance (driven by `CodingKeys`) is unaffected — it still populates every field from the wire.
    init(accountID: UUID, joinedAt: Date, pendingNameCiphertextBase64: String? = nil) {
        self.accountID = accountID
        self.joinedAt = joinedAt
        self.pendingNameCiphertextBase64 = pendingNameCiphertextBase64
    }

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case joinedAt = "joined_at"
        case pendingNameCiphertextBase64 = "pending_name_ciphertext"
    }
}

struct AdmitMemberParams: Encodable, Sendable {
    var clickID: UUID
    var accountID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case accountID = "p_account_id"
    }
}

// MARK: - Family 4: Opt-in and roster

struct OptInPersonParams: Encodable, Sendable {
    var clickID: UUID
    var personID: UUID
    /// A consent reference (free text), recorded with the opt-in. Optional.
    var consentRef: String?

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case personID = "p_person_id"
        case consentRef = "p_consent_ref"
    }
}

struct ApproveOptinParams: Encodable, Sendable {
    var optinID: UUID

    enum CodingKeys: String, CodingKey {
        case optinID = "p_optin_id"
    }
}

// MARK: - Family 6: Key distribution (the Storage Port) [P]

struct StoreEmbeddingParams: Encodable, Sendable {
    var personID: UUID
    /// 0..5 — which of the person's six template slots this ciphertext fills.
    var templateIndex: Int
    /// The encrypted template, base64.
    var ciphertextBase64: String
    /// The MobileFaceNet model version that produced the embedding.
    var modelVersion: String

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case templateIndex = "p_template_index"
        case ciphertextBase64 = "p_ciphertext"
        case modelVersion = "p_model_version"
    }
}

/// One element of `distribute_group_key`'s `member_wraps[]` jsonb array (0009).
struct MemberWrap: Encodable, Sendable {
    var accountID: UUID
    /// The Click group key wrapped under this member's identity public key, base64.
    var wrappedGroupKeyBase64: String

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case wrappedGroupKeyBase64 = "wrapped_group_key"
    }
}

struct DistributeGroupKeyParams: Encodable, Sendable {
    var clickID: UUID
    var version: Int
    var memberWraps: [MemberWrap]

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case version = "p_version"
        case memberWraps = "p_member_wraps"
    }
}

struct FetchClickParams: Encodable, Sendable {
    var clickID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
    }
}

// MARK: - Family 6 row types (table-returning fetch RPCs)

/// Params for `put_group_key_vault_wrap` (0054, ADR-0019 Option B) — escrow the caller's own
/// group-key vault wrap for one version. The wrap is base64 of the group key sealed under the
/// account's vault key (AES-256-GCM); the server stores opaque bytea and interprets nothing.
struct PutGroupKeyVaultWrapParams: Encodable, Sendable {
    var groupKeyVersionID: UUID
    var wrappedGroupKeyBase64: String

    enum CodingKeys: String, CodingKey {
        case groupKeyVersionID = "p_group_key_version_id"
        case wrappedGroupKeyBase64 = "p_wrapped_group_key"
    }
}

/// One row of `fetch_my_group_key_vault_wraps` (0054, ADR-0019 Option B). The caller's own
/// group-key vault wrap for one version, opaque base64 — the iCloud-escrowed vault key unseals it.
struct GroupKeyVaultWrapRow: Decodable, Sendable {
    let groupKeyVersionID: UUID
    let version: Int
    /// The group key wrapped under the account's vault key, base64.
    let wrappedGroupKeyBase64: String

    enum CodingKeys: String, CodingKey {
        case groupKeyVersionID = "group_key_version_id"
        case version
        case wrappedGroupKeyBase64 = "wrapped_group_key"
    }
}

/// One row of `fetch_my_group_key_wraps` (0009). Opaque base64.
struct GroupKeyWrapRow: Decodable, Sendable {
    let groupKeyVersionID: UUID
    let version: Int
    /// The caller's wrapped group key, base64 — the Secure Enclave unwraps it.
    let wrappedGroupKeyBase64: String

    enum CodingKeys: String, CodingKey {
        case groupKeyVersionID = "group_key_version_id"
        case version
        case wrappedGroupKeyBase64 = "wrapped_group_key"
    }
}

/// One row of `fetch_roster_ciphertext` (0009). All ciphertext is opaque base64.
struct RosterCiphertextRow: Decodable, Sendable {
    let personID: UUID
    let templateIndex: Int
    /// The encrypted template, base64.
    let embeddingCiphertextBase64: String
    let modelVersion: String?
    let groupKeyVersionID: UUID
    /// The person's content key wrapped under the Click group key, base64.
    let wrappedContentKeyBase64: String

    enum CodingKeys: String, CodingKey {
        case personID = "person_id"
        case templateIndex = "template_index"
        case embeddingCiphertextBase64 = "embedding_ciphertext"
        case modelVersion = "model_version"
        case groupKeyVersionID = "group_key_version_id"
        case wrappedContentKeyBase64 = "wrapped_content_key"
    }
}

// =====================================================================================
// MARK: - 2d follow-up: remaining RPC params + DTOs (data-model.md §7; migrations 0006–0011)
// =====================================================================================
//
// Same conventions as above: CodingKeys map camelCase → the `p_`-prefixed snake_case
// params; enums serialise as their Postgres labels; ciphertext / wrapped keys cross as
// base64 `String`; nested jsonb-array elements use bare (un-prefixed) field names because
// they are object fields, not RPC parameters.

// MARK: - Family 1 remainder: account data export

// `export_my_data()` takes no params and returns `jsonb`. It needs no Params struct;
// `ApiClient.exportMyData()` decodes the opaque object into `ExportedAccountData` below.

/// The opaque `jsonb` blob `export_my_data` returns (0006). Its internal shape is owned
/// by the RPC (a POPIA/GDPR data-subject export); the client carries it verbatim, so we
/// model it as a passthrough JSON value rather than pinning a schema that lives server-side.
typealias ExportedAccountData = JSONValue

// MARK: - Family 2 remainder: person + guardianship lifecycle

struct UpdatePersonParams: Encodable, Sendable {
    var personID: UUID
    /// New display name as BASE64 CIPHERTEXT (sealed under the person's content key, migration
    /// 0020). `nil` leaves the name unchanged (the RPC defaults the arg to null). `text` base64,
    /// decoded in-SQL — never a raw bytea param (double-encode trap). A plaintext name is NEVER
    /// sent; this is also the lazy-migration backfill write for a legacy plaintext row.
    var displayNameCiphertextBase64: String?
    /// New age band as BASE64 CIPHERTEXT (sealed under the person's content key, migration 0025).
    /// `nil` leaves the age band unchanged (the RPC defaults the arg to null). `text` base64,
    /// decoded in-SQL — never a raw bytea param (double-encode trap). A plaintext age-band enum is
    /// NEVER sent; this is also the lazy-migration backfill write for a legacy plaintext age band.
    var ageBandCiphertextBase64: String?

    // MARK: #813 — structured name: the rename / edit / PROPAGATION / backfill write (migration 0079)
    /// New FIRST NAME as BASE64 CIPHERTEXT (sealed under the person's content key, migration 0079).
    /// `nil` leaves it unchanged (the RPC defaults the arg to null), so a caller renaming only the display
    /// name never wipes a captured structured name.
    var firstNameCiphertextBase64: String?
    /// New SURNAME as BASE64 CIPHERTEXT (sealed under the person's content key, migration 0079). `nil`
    /// leaves it unchanged.
    ///
    /// THIS IS THE PROPAGATION SEAM. A guardian filling or correcting a surname on the FAMILY record
    /// writes it here; because there is exactly ONE person row and every inheriting Click reads THAT row
    /// through its own `.group` wrap, the edit IS what every school / peer Click reads on its next read.
    /// Nothing fans out and nothing can drift — the school never captures, it inherits.
    var surnameCiphertextBase64: String?

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case displayNameCiphertextBase64 = "p_display_name_ciphertext"
        case ageBandCiphertextBase64 = "p_age_band_ciphertext"
        // #813
        case firstNameCiphertextBase64 = "p_first_name_ciphertext"
        case surnameCiphertextBase64 = "p_surname_ciphertext"
    }

    init(personID: UUID,
         displayNameCiphertextBase64: String? = nil,
         ageBandCiphertextBase64: String? = nil,
         // #813 — trailing + defaulted, so every existing call site compiles unchanged.
         firstNameCiphertextBase64: String? = nil,
         surnameCiphertextBase64: String? = nil) {
        self.personID = personID
        self.displayNameCiphertextBase64 = displayNameCiphertextBase64
        self.ageBandCiphertextBase64 = ageBandCiphertextBase64
        self.firstNameCiphertextBase64 = firstNameCiphertextBase64
        self.surnameCiphertextBase64 = surnameCiphertextBase64
    }
}

struct ProposeGuardianParams: Encodable, Sendable {
    var personID: UUID
    /// The account being invited to co-guardian the person. Half of a two-sided
    /// grant: `propose_guardian` writes a durable pending proposal naming this
    /// account; `accept_guardian` only mints the guardianship if THIS account is
    /// the one that accepts (migration 0030 — server-enforced two-sided consent).
    var proposedAccountID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case proposedAccountID = "p_proposed_account_id"
    }
}

struct AcceptGuardianParams: Encodable, Sendable {
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
    }
}

struct DeletePersonParams: Encodable, Sendable {
    /// The person to PURGE server-side (their crypto rows, opt-ins, guardianships, and the person row).
    /// Guardian-gated + idempotent server-side (migration 0056) — a non-guardian fails loud, an already-
    /// gone person succeeds as a no-op.
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
    }
}

struct RevokeGuardianProposalParams: Encodable, Sendable {
    var personID: UUID
    /// The proposed co-guardian whose pending proposal is being withdrawn.
    var proposedAccountID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case proposedAccountID = "p_proposed_account_id"
    }
}

struct HandoverPersonParams: Encodable, Sendable {
    var personID: UUID
    /// The account that becomes the person's new primary guardian.
    var newAccountID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case newAccountID = "p_new_account_id"
    }
}

struct SetBiometricPauseParams: Encodable, Sendable {
    var personID: UUID
    /// Optional free-text reason recorded with the pause.
    var reason: String?

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case reason = "p_reason"
    }

    init(personID: UUID, reason: String? = nil) {
        self.personID = personID
        self.reason = reason
    }
}

// MARK: - Family 2 remainder: Click-scoped co-guardianship requests (#339, backend PR #391)
//
// The second-guardian path for the duplicate-child case: when a guardian goes to opt a child into a
// Click and the on-device Click-scoped duplicate check finds the same face already enrolled there by
// ANOTHER guardian, the right move is to JOIN that existing record as a co-guardian — not to mint a
// second Person record for one physical child (the consent/revocation/roster-accounting gap #339
// describes). These four params/rows wrap the request → inbox → accept/decline RPCs the backend added.
// The request is gated server-side (caller is a Click member + the child is opted into that Click), so
// the "already enrolled?" knowledge never leaks across the Click boundary.

struct RequestGuardianshipParams: Encodable, Sendable {
    /// The EXISTING (other guardian's) Person record the caller wants to co-guardian — the person id of
    /// the already-enrolled child the duplicate check matched in this Click.
    var personID: UUID
    /// The Click whose roster the duplicate was found in. The request is scoped to it server-side.
    var clickID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case clickID = "p_click_id"
    }
}

struct AcceptGuardianshipRequestParams: Encodable, Sendable {
    var requestID: UUID

    enum CodingKeys: String, CodingKey {
        case requestID = "p_request_id"
    }
}

struct DeclineGuardianshipRequestParams: Encodable, Sendable {
    var requestID: UUID

    enum CodingKeys: String, CodingKey {
        case requestID = "p_request_id"
    }
}

/// One row of `list_guardianship_requests_for_me` — a pending co-guardianship request for a child the
/// caller is the canonical guardian of. The CodingKeys map to the BARE column names the RPC emits.
struct GuardianshipRequestRow: Decodable, Sendable, Identifiable, Equatable {
    let requestID: UUID
    let personID: UUID
    let clickID: UUID
    /// The account asking to co-guardian the child. No name here — the inbox shows a short id stub
    /// (the account-identity / cross-account name gap, same as the pending-members queue), never a
    /// fabricated name.
    let requesterAccountID: UUID
    let createdAt: Date

    var id: UUID { requestID }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case personID = "person_id"
        case clickID = "click_id"
        case requesterAccountID = "requester_account_id"
        case createdAt = "created_at"
    }
}

// MARK: - Family 3 remainder: click governance

struct UpdateClickParams: Encodable, Sendable {
    var clickID: UUID
    /// New name as BASE64 CIPHERTEXT (sealed under the Click's group key, migration 0023). `nil`
    /// leaves the name unchanged (the RPC defaults the arg to null). `text` base64, decoded in-SQL —
    /// never a raw bytea param (double-encode trap). A plaintext name is NEVER sent; this is also the
    /// lazy-migration backfill write for a legacy plaintext Click.
    var nameCiphertextBase64: String?
    /// New category. `nil` leaves it unchanged.
    var category: ClickCategory?
    /// New SERVER-VISIBLE name (migration 0134, ADR-0063 Decision 1). `nil` leaves the published name
    /// unchanged — it does NOT clear it; clearing is `clearNameServerVisible`, because "" and nil are
    /// different facts about a Click and a sentinel would collapse them. A BLANK string is refused by
    /// the RPC rather than stored or trimmed, so send nil, never "".
    ///
    /// There is deliberately no "supply both names together" rule: ADR-0063 §3.6 resolves the sealed
    /// and readable names by PRECEDENCE — where a readable name exists it IS the Click's name — which
    /// a console (holding no group key, able to write only the readable half) can obey and a
    /// synchronisation rule could not. So a rename that sends only the ciphertext is legal and leaves
    /// the published name standing.
    var nameServerVisible: String?
    /// Explicitly drop the Click's server-visible name, putting it back to "no server-visible name".
    /// `nil` (the default) omits the argument and the RPC's own `false` applies. Forward-only in the
    /// same sense as key revocation: the server stops holding the name; it does not un-see it.
    var clearNameServerVisible: Bool?

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case nameCiphertextBase64 = "p_name_ciphertext"
        case category = "p_category"
        case nameServerVisible = "p_name_server_visible"
        case clearNameServerVisible = "p_clear_name_server_visible"
    }

    init(clickID: UUID,
         nameCiphertextBase64: String? = nil,
         category: ClickCategory? = nil,
         nameServerVisible: String? = nil,
         clearNameServerVisible: Bool? = nil) {
        self.clickID = clickID
        self.nameCiphertextBase64 = nameCiphertextBase64
        self.category = category
        self.nameServerVisible = nameServerVisible
        self.clearNameServerVisible = clearNameServerVisible
    }
}

struct SetAdminParams: Encodable, Sendable {
    var clickID: UUID
    var accountID: UUID
    /// Whether the member becomes (true) or loses (false) governance rights.
    var isAdmin: Bool

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case accountID = "p_account_id"
        case isAdmin = "p_is_admin"
    }
}

// MARK: - Streaming Click controls (migration 0052)

/// `set_streaming_enabled(p_click_id, p_enabled)` — turn this Click's streaming on/off. Admin-gated;
/// the RPC rejects a family-category Click (a family never streams). Mirrors `UpdateClickParams`'s shape.
struct SetStreamingEnabledParams: Encodable, Sendable {
    var clickID: UUID
    var enabled: Bool

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case enabled = "p_enabled"
    }
}

/// `set_stream_ttl_days(p_click_id, p_days)` — set this Click's stream retention window. Admin-gated;
/// the RPC enforces the 7…90 range (server CHECK is the braces to the inline editor's belt).
struct SetStreamTtlDaysParams: Encodable, Sendable {
    var clickID: UUID
    var days: Int

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case days = "p_days"
    }
}

/// `set_receive_scope(p_click_id, p_scope)` — a member sets their OWN per-Click receive preference
/// (`off` / `mine` / `all`). Caller-scoped (sets the caller's own `membership.receive_scope`), member-
/// gated; the RPC rejects `all` for an ordinary member of a school-category Click. The same RPC the
/// streaming-relay seam calls; this is the lightweight `ApiClient` wrapper the Clicks member surface
/// uses. Named distinctly from the relay's own file-private `SetReceiveScopeParams` (same wire shape,
/// different surface) so the two don't collide at module scope.
struct SetMemberReceiveScopeParams: Encodable, Sendable {
    var clickID: UUID
    var scope: ReceiveScope

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case scope = "p_scope"
    }
}

/// `set_stream_notifications_enabled(p_click_id, p_enabled)` — a member toggles their OWN per-Click Stream
/// push-poke preference. Caller-scoped (sets the caller's own `membership.stream_notifications_enabled`),
/// member-gated; orthogonal to `receive_scope` (in-app delivery vs APNs pokes). The lightweight
/// `ApiClient` wrapper the Clicks member surface uses.
struct SetStreamNotificationsEnabledParams: Encodable, Sendable {
    var clickID: UUID
    var enabled: Bool

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case enabled = "p_enabled"
    }
}

struct RemoveMemberParams: Encodable, Sendable {
    var clickID: UUID
    var accountID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case accountID = "p_account_id"
    }
}

// `leave_click(p_click_id)`, `archive_click(p_click_id)`, `delete_click(p_click_id)` all
// take just a click id — they reuse `FetchClickParams` (`p_click_id`), defined above.

// MARK: - Family 4 remainder: opt-in rejection / opt-out

struct RejectOptinParams: Encodable, Sendable {
    var optinID: UUID
    /// Optional free-text reason recorded with the rejection.
    var reason: String?

    enum CodingKeys: String, CodingKey {
        case optinID = "p_optin_id"
        case reason = "p_reason"
    }

    init(optinID: UUID, reason: String? = nil) {
        self.optinID = optinID
        self.reason = reason
    }
}

struct OptOutPersonParams: Encodable, Sendable {
    var clickID: UUID
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case personID = "p_person_id"
    }
}

/// `admin_remove_person(p_click_id, p_person_id)` (migration 0053 / ADR-0018) — an ADMIN removes a
/// recognised person from THIS Click's roster (the admin's roster-curation lever in the immediate-opt-in
/// model). `is_admin`-gated server-side (distinct from `opt_out_person`, which stays guardian-only): a
/// non-admin's call fails loud (the model surfaces it and keeps the person). Marks the opt-in 'rejected'
/// (the removal stands — a guardian cannot silently re-add) and drops the person's group-key wraps for the
/// Click. Forward-only: it does not recall already-streamed copies.
struct AdminRemovePersonParams: Encodable, Sendable {
    var clickID: UUID
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case personID = "p_person_id"
    }
}

/// `set_distribution(p_person_id, p_click_id, p_distribute)` (migration 0052) — a GUARDIAN sets whether one
/// recognised child APPEARS in shared (published) copies for one Click. `is_guardian`-gated server-side: a
/// non-guardian's call fails (the model surfaces it fail-loud and reverts). PostgREST keys the RPC body by
/// NAME, so the property order here is not load-bearing; the CodingKeys map to the RPC's exact arg names.
struct SetDistributionParams: Encodable, Sendable {
    var personID: UUID
    var clickID: UUID
    var distribute: Bool

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case clickID = "p_click_id"
        case distribute = "p_distribute"
    }
}

/// `withdraw_distribution(p_person_id, p_click_id)` (migration 0045) — a GUARDIAN stops onward delivery of
/// the photos of one dependent that this Click has ALREADY published. `is_guardian`-gated server-side.
///
/// This is NOT `set_distribution(false)` under another name, and the two must never be collapsed.
/// `set_distribution` is forward-only BY DESIGN — it writes the consent flag and deliberately leaves the
/// revoked marker alone, so copies already streamed keep flowing. `withdraw_distribution` advances the
/// Click's distribution epoch and stamps `distribution_revocation.revoked_epoch` at the new value, which
/// makes delivery-gate clause 5 (`_stream_blob_deliverable_to`) refuse every already-published blob this
/// dependent is a subject of. Immediate, and pending on nobody.
///
/// The blobs are DENIED, never destroyed: they keep their `state='live'` row and their storage object and
/// age out on their own retention clock. Crypto-shredding here would be irreversible, would foreclose the
/// photographer correction loop, and would take out a photo other families' children are also in on one
/// parent's tap.
///
/// The RPC returns the new epoch; the app discards it (nothing on the client is keyed by it).
struct WithdrawDistributionParams: Encodable, Sendable {
    var personID: UUID
    var clickID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case clickID = "p_click_id"
    }
}

// MARK: - Family 5: premises (0008)

/// `public.premises_kind` (0003). A premises is `permanent` (always active for the Click) or
/// `event` (active only within its `start_at…end_at` window). The on-device evaluator gates an
/// event premises on `now ∈ [start_at, end_at]`; a permanent premises has no window.
enum PremisesKind: String, Codable, Sendable, Equatable {
    case permanent
    case event
}

/// One row of `list_my_premises()` (0021) — a single premises of one of the caller's Clicks, the
/// data the on-device premises-scoped recognition union evaluates point-in-polygon against
/// (PROTOCOL.md §7.9). The read returns rows for ALL the caller's Clicks (active+pending
/// memberships); the client filters by its `can_capture`+`active` Clicks (`list_my_clicks`) and
/// runs the geo + event-window test locally — the device location NEVER reaches the server.
///
/// `polygon` is PLAINTEXT GeoJSON (v1; premises-encryption is v2, data-model.md §5.1). An `event`
/// row carries `start_at`/`end_at` (NULL for a permanent row); the evaluator honours the window.
/// `Identifiable` via the premises id so a row drops straight into a `ForEach`. `Equatable` so a
/// cached `[PremisesRow]` can be diffed cheaply.
struct PremisesRow: Decodable, Sendable, Identifiable, Equatable {
    let premisesID: UUID
    let clickID: UUID
    let kind: PremisesKind
    let label: String
    /// The GeoJSON polygon, plaintext (v1). The exterior ring is the first ring; the on-device
    /// evaluator ignores holes (we don't author them).
    let polygon: GeoJSONPolygon
    /// Event-window start; NULL for a permanent premises.
    let startAt: Date?
    /// Event-window end; NULL for a permanent premises.
    let endAt: Date?

    var id: UUID { premisesID }

    enum CodingKeys: String, CodingKey {
        case premisesID = "id"
        case clickID = "click_id"
        case kind
        case label
        case polygon
        case startAt = "start_at"
        case endAt = "end_at"
    }

    init(premisesID: UUID, clickID: UUID, kind: PremisesKind, label: String,
         polygon: GeoJSONPolygon, startAt: Date?, endAt: Date?) {
        self.premisesID = premisesID
        self.clickID = clickID
        self.kind = kind
        self.label = label
        self.polygon = polygon
        self.startAt = startAt
        self.endAt = endAt
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(premisesID, forKey: .premisesID)
        try c.encode(clickID, forKey: .clickID)
        try c.encode(kind, forKey: .kind)
        try c.encode(label, forKey: .label)
        try c.encode(polygon, forKey: .polygon)
        try c.encodeIfPresent(startAt, forKey: .startAt)
        try c.encodeIfPresent(endAt, forKey: .endAt)
    }
}

extension PremisesRow: Encodable {}

struct AddPremisesParams: Encodable, Sendable {
    var clickID: UUID
    var label: String
    /// The GeoJSON polygon; carried verbatim into the `polygon` jsonb column.
    var polygon: GeoJSONPolygon

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case label = "p_label"
        case polygon = "p_polygon"
    }
}

struct AddEventPremisesParams: Encodable, Sendable {
    var clickID: UUID
    var label: String
    var polygon: GeoJSONPolygon
    var startAt: Date
    var endAt: Date
    /// Optional notification copy dispatched to parents by the notification layer.
    var notifyCopy: String?

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case label = "p_label"
        case polygon = "p_polygon"
        case startAt = "p_start_at"
        case endAt = "p_end_at"
        case notifyCopy = "p_notify_copy"
    }

    init(clickID: UUID, label: String, polygon: GeoJSONPolygon,
         startAt: Date, endAt: Date, notifyCopy: String? = nil) {
        self.clickID = clickID
        self.label = label
        self.polygon = polygon
        self.startAt = startAt
        self.endAt = endAt
        self.notifyCopy = notifyCopy
    }
}

struct ExtendEventParams: Encodable, Sendable {
    var premisesID: UUID
    var newEndAt: Date

    enum CodingKeys: String, CodingKey {
        case premisesID = "p_premises_id"
        case newEndAt = "p_new_end_at"
    }
}

/// Params for `update_event_window` (#438): rewrites BOTH ends of an event window. Unlike
/// `extend_event` (end-only), this carries the new start AND end — the backend re-validates
/// `endsAt > startsAt` and that the premises is event-kind.
struct UpdateEventWindowParams: Encodable, Sendable {
    var eventID: UUID
    var startsAt: Date
    var endsAt: Date

    enum CodingKeys: String, CodingKey {
        case eventID = "p_event_id"
        case startsAt = "p_starts_at"
        case endsAt = "p_ends_at"
    }
}

/// Params for `set_premises_window` (#438): the UI unification mutator that flips one place between
/// PERMANENT (both dates `nil` ⇒ always-on) and TIME-LIMITED (both dates set ⇒ an event window). Sending
/// exactly one date is rejected server-side; the client always sends both-or-neither.
struct SetPremisesWindowParams: Encodable, Sendable {
    var premisesID: UUID
    var startsAt: Date?
    var endsAt: Date?

    enum CodingKeys: String, CodingKey {
        case premisesID = "p_premises_id"
        case startsAt = "p_starts_at"
        case endsAt = "p_ends_at"
    }
}

struct UpdatePremisesParams: Encodable, Sendable {
    var premisesID: UUID
    /// New label. `nil` leaves it unchanged.
    var label: String?
    /// New polygon. `nil` leaves it unchanged.
    var polygon: GeoJSONPolygon?

    enum CodingKeys: String, CodingKey {
        case premisesID = "p_premises_id"
        case label = "p_label"
        case polygon = "p_polygon"
    }

    init(premisesID: UUID, label: String? = nil, polygon: GeoJSONPolygon? = nil) {
        self.premisesID = premisesID
        self.label = label
        self.polygon = polygon
    }
}

struct DeletePremisesParams: Encodable, Sendable {
    var premisesID: UUID

    enum CodingKeys: String, CodingKey {
        case premisesID = "p_premises_id"
    }
}

struct EventExcludePersonParams: Encodable, Sendable {
    var premisesID: UUID
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case premisesID = "p_premises_id"
        case personID = "p_person_id"
    }
}

// MARK: - Family 6 remainder: content-key wraps, rotation, pubkey fetch (0009)

/// One element of `put_content_key_wraps`'s `wraps[]` jsonb array (0009). A vault wrap
/// carries `wrappedUnder == .vaultKey` and **no** `groupKeyVersionID`; a group wrap
/// carries `.groupKey` **and** a `groupKeyVersionID`. The RPC raises if that invariant
/// is violated, so callers construct via the two factory helpers.
struct ContentKeyWrap: Encodable, Sendable {
    var wrappedUnder: WrappedUnder
    /// Required for a group-key wrap; must be absent for a vault-key wrap.
    var groupKeyVersionID: UUID?
    /// The person's content key sealed under the chosen key, base64.
    var wrappedContentKeyBase64: String

    enum CodingKeys: String, CodingKey {
        case wrappedUnder = "wrapped_under"
        case groupKeyVersionID = "group_key_version_id"
        case wrappedContentKeyBase64 = "wrapped_content_key"
    }

    /// A wrap sealed under the person's vault key (no group-key version).
    static func vault(wrappedContentKeyBase64: String) -> ContentKeyWrap {
        ContentKeyWrap(wrappedUnder: .vaultKey, groupKeyVersionID: nil,
                       wrappedContentKeyBase64: wrappedContentKeyBase64)
    }

    /// A wrap sealed under a specific Click group-key version.
    static func group(versionID: UUID, wrappedContentKeyBase64: String) -> ContentKeyWrap {
        ContentKeyWrap(wrappedUnder: .groupKey, groupKeyVersionID: versionID,
                       wrappedContentKeyBase64: wrappedContentKeyBase64)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(wrappedUnder, forKey: .wrappedUnder)
        // Omit the group-key version for a vault wrap (the RPC rejects a stray value).
        try c.encodeIfPresent(groupKeyVersionID, forKey: .groupKeyVersionID)
        try c.encode(wrappedContentKeyBase64, forKey: .wrappedContentKeyBase64)
    }
}

struct PutContentKeyWrapsParams: Encodable, Sendable {
    var personID: UUID
    var wraps: [ContentKeyWrap]

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case wraps = "p_wraps"
    }
}

/// One element of `rotate_group_key`'s `rewrapped_content_keys[]` jsonb array (0009).
/// The wrap is always under the *new* group-key version, so only the person id and the
/// re-wrapped key travel (the version is implied by the rotation).
struct RewrappedContentKey: Encodable, Sendable {
    var personID: UUID
    /// The person's content key re-sealed under the new group-key version, base64.
    var wrappedContentKeyBase64: String

    enum CodingKeys: String, CodingKey {
        case personID = "person_id"
        case wrappedContentKeyBase64 = "wrapped_content_key"
    }
}

/// One active member's re-sealed name carried in `rotate_group_key`'s `p_name_reseals.members`
/// (migration 0031, PROTOCOL.md §9.6). The admin decrypted this member's name under the OLD group
/// key and re-sealed it under the NEW key; `nameVersion` is the bumped `member_name_version`.
/// Bare (un-prefixed) field names — it is a jsonb-array element, not an RPC parameter.
struct MemberNameReseal: Encodable, Sendable {
    var accountID: UUID
    /// The member's display name re-sealed under the NEW Click group-key version, base64.
    var nameCiphertextBase64: String
    /// The bumped `member_name_version` the re-seal lands at.
    var nameVersion: Int

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case nameCiphertextBase64 = "name_ciphertext"
        case nameVersion = "name_version"
    }
}

/// The group-key-sealed PII re-sealed under the new version on rotation (migration 0031,
/// PROTOCOL.md §9.6). Sent as `rotate_group_key`'s `p_name_reseals` object: the Click name (one
/// scalar) plus each active member's re-sealed name. Inviter names are NOT re-sealed — rotation
/// revokes live invites instead (the link's old-version inviter-name ciphertext would fail closed).
/// Bare field names — it is a jsonb object, not an RPC parameter.
struct GroupNameReseals: Encodable, Sendable {
    /// The Click name re-sealed under the NEW group-key version, base64, or `nil` to leave it as-is.
    var clickNameCiphertextBase64: String?
    /// Each active member's re-sealed name. May be empty (no members had a name to carry over).
    var members: [MemberNameReseal]

    enum CodingKeys: String, CodingKey {
        case clickNameCiphertextBase64 = "click_name"
        case members
    }

    init(clickNameCiphertextBase64: String? = nil, members: [MemberNameReseal] = []) {
        self.clickNameCiphertextBase64 = clickNameCiphertextBase64
        self.members = members
    }
}

struct RotateGroupKeyParams: Encodable, Sendable {
    var clickID: UUID
    /// The version the caller believes is current (optimistic-concurrency guard).
    var expectedVersion: Int
    /// The new version to install (must be `expectedVersion + 1`, enforced server-side).
    var newVersion: Int
    /// The new-version group-key wrap per remaining member.
    var memberWraps: [MemberWrap]
    /// Roster content keys re-wrapped under the new version (carry-over). May be empty.
    var rewrappedContentKeys: [RewrappedContentKey]
    /// The group-key-sealed PII re-sealed under the new version (Click name + member names,
    /// migration 0031 / PROTOCOL.md §9.6).
    var nameReseals: GroupNameReseals
    /// The removed account whose group-key wraps to delete defence-in-depth across all versions.
    /// `nil` for a leave-driven rotation (the leaver's 'left' membership already excludes them).
    var removedAccountID: UUID?

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case expectedVersion = "p_expected_version"
        case newVersion = "p_new_version"
        case memberWraps = "p_member_wraps"
        case rewrappedContentKeys = "p_rewrapped_content_keys"
        case nameReseals = "p_name_reseals"
        case removedAccountID = "p_removed_account_id"
    }

    init(clickID: UUID, expectedVersion: Int, newVersion: Int,
         memberWraps: [MemberWrap], rewrappedContentKeys: [RewrappedContentKey] = [],
         nameReseals: GroupNameReseals = GroupNameReseals(), removedAccountID: UUID? = nil) {
        self.clickID = clickID
        self.expectedVersion = expectedVersion
        self.newVersion = newVersion
        self.memberWraps = memberWraps
        self.rewrappedContentKeys = rewrappedContentKeys
        self.nameReseals = nameReseals
        self.removedAccountID = removedAccountID
    }
}

/// One row of `fetch_rotation_reseal_inputs` (migration 0031) — the admin device's pre-rotation
/// read. One row per active member; `clickNameCiphertextBase64` repeats the single Click-name
/// scalar on every row (the device reads it once). All opaque base64.
struct RotationReSealInputRow: Decodable, Sendable {
    /// The Click name ciphertext under the OLD group key, base64, or `nil` (unset / non-admin).
    let clickNameCiphertextBase64: String?
    let accountID: UUID
    /// The member's identity public key (the new-key wrap target), base64, or `nil` if unpublished.
    let identityPublicKeyBase64: String?
    /// The member's name ciphertext under the OLD group key, base64, or `nil` if unset.
    let memberNameCiphertextBase64: String?
    let memberNameVersion: Int?

    enum CodingKeys: String, CodingKey {
        case clickNameCiphertextBase64 = "click_name_ciphertext"
        case accountID = "account_id"
        case identityPublicKeyBase64 = "identity_public_key"
        case memberNameCiphertextBase64 = "member_name_ciphertext"
        case memberNameVersion = "member_name_version"
    }
}

struct FetchAccountPubkeyParams: Encodable, Sendable {
    var accountID: UUID

    enum CodingKeys: String, CodingKey {
        case accountID = "p_account_id"
    }
}

/// Params for `fetch_my_person_vault_wrap` (0029) — the owned person whose vault-key content-key
/// wrap to read back for home-Click-independent content-key recovery (the name/age-band backfill).
struct FetchMyPersonVaultWrapParams: Encodable, Sendable {
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
    }
}

// MARK: - Family 7: licences and billing (0010)

struct SyncSubscriptionParams: Encodable, Sendable {
    var provider: SubscriptionProvider
    /// The provider's external reference (e.g. an Apple original transaction id).
    var externalRef: String
    var seats: Int
    /// Optional tier label. `nil` lets the RPC default it.
    var tier: String?
    /// Optional renewal timestamp. `nil` leaves it unset.
    var renewsAt: Date?
    /// Optional trial-end timestamp. `nil` leaves it unset.
    var trialEndsAt: Date?

    enum CodingKeys: String, CodingKey {
        case provider = "p_provider"
        case externalRef = "p_external_ref"
        case seats = "p_seats"
        case tier = "p_tier"
        case renewsAt = "p_renews_at"
        case trialEndsAt = "p_trial_ends_at"
    }

    init(provider: SubscriptionProvider, externalRef: String, seats: Int,
         tier: String? = nil, renewsAt: Date? = nil, trialEndsAt: Date? = nil) {
        self.provider = provider
        self.externalRef = externalRef
        self.seats = seats
        self.tier = tier
        self.renewsAt = renewsAt
        self.trialEndsAt = trialEndsAt
    }
}

struct AssignLicenceParams: Encodable, Sendable {
    var licenceID: UUID
    var assigneeAccountID: UUID

    enum CodingKeys: String, CodingKey {
        case licenceID = "p_licence_id"
        case assigneeAccountID = "p_assignee_account_id"
    }
}

struct AcceptLicenceParams: Encodable, Sendable {
    var licenceID: UUID

    enum CodingKeys: String, CodingKey {
        case licenceID = "p_licence_id"
    }
}

struct RevokeLicenceParams: Encodable, Sendable {
    var licenceID: UUID

    enum CodingKeys: String, CodingKey {
        case licenceID = "p_licence_id"
    }
}

struct TransferLicenceParams: Encodable, Sendable {
    var licenceID: UUID
    var newAssignee: UUID

    enum CodingKeys: String, CodingKey {
        case licenceID = "p_licence_id"
        case newAssignee = "p_new_assignee"
    }
}

// MARK: - Family 8: approvals and audit (0011)

struct BulkApproveParams: Encodable, Sendable {
    /// The opt-in ids to approve in one batch (all must be in Clicks the caller admins).
    var optinIDs: [UUID]

    enum CodingKeys: String, CodingKey {
        case optinIDs = "p_optin_ids"
    }
}

struct BulkRejectParams: Encodable, Sendable {
    var optinIDs: [UUID]
    /// Optional free-text reason recorded with each rejection.
    var reason: String?

    enum CodingKeys: String, CodingKey {
        case optinIDs = "p_optin_ids"
        case reason = "p_reason"
    }

    init(optinIDs: [UUID], reason: String? = nil) {
        self.optinIDs = optinIDs
        self.reason = reason
    }
}

/// Optional filters for `fetch_audit_log`'s `p_filters` jsonb (0011). The RPC reads
/// `action`, `since`, and `limit` out of the object; all are optional. We omit nil
/// fields so the server falls back to its own defaults (e.g. limit 500).
struct AuditLogFilters: Encodable, Sendable {
    /// Restrict to one action label. `nil` → all actions.
    var action: String?
    /// Only entries at or after this instant. `nil` → no lower bound.
    var since: Date?
    /// Cap on rows returned. `nil` → the server default (500).
    var limit: Int?

    enum CodingKeys: String, CodingKey {
        case action
        case since
        case limit
    }

    init(action: String? = nil, since: Date? = nil, limit: Int? = nil) {
        self.action = action
        self.since = since
        self.limit = limit
    }
}

struct FetchAuditLogParams: Encodable, Sendable {
    var clickID: UUID
    var filters: AuditLogFilters

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case filters = "p_filters"
    }

    init(clickID: UUID, filters: AuditLogFilters = AuditLogFilters()) {
        self.clickID = clickID
        self.filters = filters
    }
}

// MARK: - Family 8 row types (table-returning RPCs)

/// One row of `get_pending_approvals` (0011 / migration 0022). The pending child's display name is
/// returned as BASE64 CIPHERTEXT (sealed under the person's content key, 0020) — NOT plaintext — plus
/// the `.group` content-key wrap + its version the admin uses to recover the content key (the admin is
/// a Click member, so holds that group key) and decrypt the name on-device. `outlierFlag` is a
/// server-side placeholder (`false`) — outlier scoring is on-device. `Equatable` so
/// `PendingApprovalsModel.State` (which carries `[PendingApprovalRow]`) is `Equatable` for the view.
struct PendingApprovalRow: Decodable, Sendable, Equatable {
    let optinID: UUID
    let personID: UUID
    /// The child's display name as BASE64 CIPHERTEXT (sealed under the person's content key, 0020), or
    /// `nil` for an unconverted legacy row. The admin decrypts it via the Click group key (recover the
    /// content key from `wrappedContentKeyBase64`, then open the name); the server returns no readable
    /// name. When `nameNeedsBackfill` is true there is no ciphertext yet (the admin shows no name —
    /// fail-closed — rather than a leaked placeholder).
    let displayNameCiphertextBase64: String?
    /// Derived: the person name has no ciphertext yet (a legacy plaintext row).
    let nameNeedsBackfill: Bool
    /// The Click group-key version the content key is wrapped under — the admin holds it as a member.
    /// `nil` only for a malformed partial opt-in (no `.group` wrap); the admin then fails closed.
    let groupKeyVersionID: UUID?
    /// The person's content key wrapped under that group-key version (the `.group` wrap the guardian
    /// wrote at opt-in), base64. The admin unwraps it with the held group key to recover the content
    /// key, then opens the name. `nil` for a malformed partial opt-in.
    let wrappedContentKeyBase64: String?
    let optedInAt: Date
    let consentRef: String?
    let outlierFlag: Bool

    enum CodingKeys: String, CodingKey {
        case optinID = "optin_id"
        case personID = "person_id"
        case displayNameCiphertextBase64 = "display_name_ciphertext"
        case nameNeedsBackfill = "name_needs_backfill"
        case groupKeyVersionID = "group_key_version_id"
        case wrappedContentKeyBase64 = "wrapped_content_key"
        case optedInAt = "opted_in_at"
        case consentRef = "consent_ref"
        case outlierFlag = "outlier_flag"
    }
}

/// One row of `my_actionable_counts()` (drill-down notifications design §5.2) — the owed-approval
/// counts for ONE Click the caller ADMINS. SERVER-BLIND: numbers only, never a name, person id, or
/// biometric — the server already structurally knows how many memberships/opt-ins sit `pending` in a
/// Click (the same state columns it needs to run the admit/approve flow). The names behind these
/// counts are decrypted on-device LATER, during the drill-down (`list_pending_members` /
/// `get_pending_approvals`), never here. One row per admin Click; the client sums `pendingAdmits +
/// pendingApprovals` for the per-Click badge and across rows for the My Clicks button's total.
/// `Identifiable` via `clickID` so it drops into a keyed map; `Equatable` so a model state carrying it
/// is `Equatable`.
struct ActionableCountRow: Decodable, Sendable, Identifiable, Equatable {
    /// A Click the caller admins. The RPC's authorisation predicate restricts rows to admin Clicks.
    let clickID: UUID
    /// Members in state `pending` awaiting this admin's admission (`admit_member` / decline).
    let pendingAdmits: Int
    /// Opt-ins in state `pending` awaiting this admin's approval (`approve_optin` / reject).
    let pendingApprovals: Int

    var id: UUID { clickID }

    /// The total owed actions for this Click — the per-Click badge number. Both families summed, since
    /// the row is already scoped to one Click the caller admins.
    var total: Int { pendingAdmits + pendingApprovals }

    enum CodingKeys: String, CodingKey {
        case clickID = "click_id"
        case pendingAdmits = "pending_admits"
        case pendingApprovals = "pending_approvals"
    }
}

/// One row of `list_click_recognised_people` (migration 0028) — an APPROVED recognised PERSON in a
/// Click (the opted-in persons, DISTINCT from members/accounts). Member-gated. The display name is
/// returned as BASE64 CIPHERTEXT (sealed under the person's content key, 0020) — never plaintext — plus
/// the `.group` content-key wrap + its version a member uses to recover the content key (a member holds
/// the Click group key) and open the name on-device. Same wrap-carrying shape as `PendingApprovalRow`,
/// for the approved roster rather than the pending queue. `Equatable` so the model's state is `Equatable`
/// for the view; `Identifiable` via `personID` so a row drops straight into a `ForEach`.
struct RecognisedPersonRow: Decodable, Sendable, Identifiable, Equatable {
    let personID: UUID
    /// The person's display name as BASE64 CIPHERTEXT (sealed under the person's content key, 0020), or
    /// `nil` for an unconverted legacy row. A member decrypts it via the Click group key (recover the
    /// content key from `wrappedContentKeyBase64`, then open the name); the server returns no readable
    /// name. A `nil`/undecryptable name fails closed to a neutral placeholder (never a leaked name).
    let displayNameCiphertextBase64: String?
    /// Derived: the person name has no ciphertext yet (a legacy plaintext row).
    let nameNeedsBackfill: Bool
    /// The Click group-key version the content key is wrapped under — the member holds it. `nil` only
    /// for a malformed partial opt-in (no `.group` wrap); the member then fails closed.
    let groupKeyVersionID: UUID?
    /// The person's content key wrapped under that group-key version (the `.group` wrap the guardian
    /// wrote at opt-in), base64. A member unwraps it with the held group key to recover the content key,
    /// then opens the name. `nil` for a malformed partial opt-in.
    let wrappedContentKeyBase64: String?
    let optedInAt: Date
    /// Whether this person is set to DISTRIBUTE into the Click's stream (`optin.distribute`, migration
    /// 0052). DECODE-OPTIONAL with a `false` default — absent from `list_click_recognised_people()` until
    /// 0052 lands, populated after; the deployed app must keep decoding the pre-migration shape. Carried
    /// here as the future per-child distribute toggle's read source; NO UI consumes it yet (that control
    /// ships later, with its enforcement). The default `= false` also defaults the synthesized memberwise
    /// init's parameter so the existing fakes/tests keep compiling.
    var distribute: Bool = false

    // MARK: #813 — the INHERITED structured name (migration 0079)
    /// The person's FIRST NAME as BASE64 CIPHERTEXT (sealed under the person's content key, migration
    /// 0079), or `nil` if no structured name was captured. A member decrypts it exactly as the display
    /// name: recover the content key from `wrappedContentKeyBase64` with the held group key, then open it.
    ///
    /// THIS IS THE INHERITANCE SURFACE. The value is read straight off the ONE person row captured at the
    /// FAMILY — this Click never captured a name of its own, and a surname the guardian fills or corrects
    /// on the family record appears here on the very next read, with nothing to sync. Fails closed: a
    /// `nil`/undecryptable name shows a neutral placeholder, never a leaked one.
    var firstNameCiphertextBase64: String? = nil
    /// The person's SURNAME as BASE64 CIPHERTEXT (migration 0079), inherited from the family capture, or
    /// `nil` — legitimately "this person has no surname" or "not captured yet"; disambiguate with
    /// `structuredNameNeedsBackfill`. Only the GUARDIAN can fill it, and only on the family record — an
    /// admin seeing a missing surname prompts the guardian rather than capturing one here.
    var surnameCiphertextBase64: String? = nil

    /// Derived: no structured name captured yet (keys on the FIRST NAME — a missing surname is optional).
    var structuredNameNeedsBackfill: Bool { firstNameCiphertextBase64 == nil }

    var id: UUID { personID }

    enum CodingKeys: String, CodingKey {
        case personID = "person_id"
        case displayNameCiphertextBase64 = "display_name_ciphertext"
        case nameNeedsBackfill = "name_needs_backfill"
        case groupKeyVersionID = "group_key_version_id"
        case wrappedContentKeyBase64 = "wrapped_content_key"
        case optedInAt = "opted_in_at"
        case distribute
        // #813
        case firstNameCiphertextBase64 = "first_name_ciphertext"
        case surnameCiphertextBase64 = "surname_ciphertext"
    }
}

extension RecognisedPersonRow {
    /// Custom wire decode. The 0028 columns decode strictly; the migration-0052 `distribute` column and the
    /// migration-0079 structured-name columns decode-OPTIONAL so BOTH the pre-migration response (columns
    /// absent) and the post-migration response decode without throwing. Lives in an extension so the struct
    /// keeps its synthesized memberwise initializer (the rigs/tests construct rows by member).
    ///
    /// A custom decoder MUST assign every stored property, including the ones carrying a default — the
    /// default only backs the memberwise init, so #813's two columns need explicit lines here or they would
    /// never be populated from the wire.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.personID = try c.decode(UUID.self, forKey: .personID)
        self.displayNameCiphertextBase64 = try c.decodeIfPresent(String.self, forKey: .displayNameCiphertextBase64)
        self.nameNeedsBackfill = try c.decode(Bool.self, forKey: .nameNeedsBackfill)
        self.groupKeyVersionID = try c.decodeIfPresent(UUID.self, forKey: .groupKeyVersionID)
        self.wrappedContentKeyBase64 = try c.decodeIfPresent(String.self, forKey: .wrappedContentKeyBase64)
        self.optedInAt = try c.decode(Date.self, forKey: .optedInAt)
        self.distribute = try c.decodeIfPresent(Bool.self, forKey: .distribute) ?? false
        // #813 — the inherited structured name (0079); absent on a pre-0079 server, hence decodeIfPresent.
        self.firstNameCiphertextBase64 = try c.decodeIfPresent(String.self, forKey: .firstNameCiphertextBase64)
        self.surnameCiphertextBase64 = try c.decodeIfPresent(String.self, forKey: .surnameCiphertextBase64)
    }
}

/// One row of `fetch_audit_log` (0011). The audit feed is plaintext metadata only — no
/// biometric content — gated to Click admins. `detail` is opaque jsonb.
struct AuditLogRow: Decodable, Sendable {
    let id: UUID
    let actorID: UUID
    let action: String
    let targetKind: String?
    let targetID: UUID?
    /// Opaque per-action metadata; the RPC owns its shape, so we carry it as JSON.
    let detail: JSONValue
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case actorID = "actor_id"
        case action
        case targetKind = "target_kind"
        case targetID = "target_id"
        case detail
        case createdAt = "created_at"
    }
}

// MARK: - JSONValue: a passthrough for opaque jsonb the layer only carries

/// A minimal JSON value type for `jsonb` payloads whose internal shape is owned by the
/// RPC (the `export_my_data` blob, an audit row's `detail`). Mirrors the layer's
/// "carry the bytes, the core owns the meaning" philosophy: we round-trip the value
/// without pinning a schema that lives server-side.
enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? c.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(
                in: c, debugDescription: "unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

// ============================================================================================
// MARK: - Biometric identity verification (slice 797-1 / issue #814, migration 0080, ADR-0045)
// ============================================================================================
//
// LOCALIZED BLOCK. Appended as one contiguous unit at the file tail so the parallel Wave-1
// slices that also edit this file conflict at most on the tail, never inside each other's types.
//
// The wire contract for the METADATA-ONLY verification receipt. What is conspicuously ABSENT
// here is the point of the feature: there is no image field, no sample field, no embedding
// field, and no raw similarity field on ANY of these types. The comparison happens on the
// admin's device against E2EE embeddings the server cannot decrypt; the fresh sample and its
// embedding are zeroed on-device the moment the decision is taken; only the verdict and a
// coarse confidence band ever cross the wire (ADR-0045).

/// `public.biometric_verification_decision` (migration 0080) — the verdict of an on-device
/// biometric identity verification. Two states only: we either vouch, or we do not. There is no
/// "failed" and no "no match", because "we could not be sure enough" and "this is a different
/// child" must read the same to everyone downstream — the product must never imply a certainty
/// it does not have. Raw values mirror the Postgres enum exactly.
///
/// The device-side source of truth for this decision is `RecognitionKit.BiometricVerifier.Outcome`;
/// the raw values are pinned to match (`BiometricVerifierTests.test_outcomeAndBucket_wireVocabularyIsStable`).
enum BiometricVerificationDecision: String, Codable, Sendable {
    /// The fresh sample cleared the (deliberately strict) verification bar against the enrolled
    /// fingerprint. Surfaced as "matched to high confidence" — a strong confidence, not a proof.
    case verified
    /// The fail-closed state. Covers both "this is visibly someone else" and "we could not be
    /// sure enough" — one state, on purpose (spec §5: a borderline result fails closed to
    /// "not confirmed", never a false green).
    case notConfirmed = "not_confirmed"
}

/// `public.biometric_confidence_bucket` (migration 0080) — the COARSE band, and the only shape
/// of the similarity allowed to leave the device. The raw cosine is a biometric-derived scalar,
/// so it stays local; a per-child fine-grained similarity is exactly the kind of quiet biometric
/// accretion this product refuses to build. Mirrors `RecognitionKit.BiometricVerifier.ConfidenceBucket`.
enum BiometricConfidenceBucket: String, Codable, Sendable {
    /// Cleared the bar with a clear margin — the comfortable "matched to high confidence" case.
    case high
    /// Within a hair of the bar, either side. Verified + medium is a real but marginal clear;
    /// not-confirmed + medium is the near-miss that failed closed.
    case medium
    /// Well below the bar — plainly not that person.
    case low
}

/// Params for `record_biometric_verification` (migration 0080) — writes the receipt AFTER the
/// device has already decided. The server is recording a fact, not deciding one: it holds no key
/// and could not re-derive this comparison.
///
/// `verificationID` is CLIENT-SUPPLIED (the phone owns the id, as in 0013 / `create_person` /
/// `enrol_person`), which is what makes a retry idempotent — a replay collides on the primary key
/// and returns the same id instead of minting a second vouch.
struct RecordBiometricVerificationParams: Encodable, Sendable {
    /// The client-owned receipt id. Idempotent on a retry.
    var verificationID: UUID
    /// The BIOMETRIC IDENTITY verified. The key: verification is global per biometric, so this is
    /// a person id and never a membership id — one vouch counts in every Click the person is in.
    var personID: UUID
    /// The Click the validator is acting under. Server-gated: the caller must be an admin of it
    /// AND the person must be on its approved recognition roster.
    var clickID: UUID
    var decision: BiometricVerificationDecision
    /// The COARSE band only. The raw cosine never leaves the device.
    var confidenceBucket: BiometricConfidenceBucket

    enum CodingKeys: String, CodingKey {
        case verificationID = "p_verification_id"
        case personID = "p_person_id"
        case clickID = "p_click_id"
        case decision = "p_decision"
        case confidenceBucket = "p_confidence_bucket"
    }
}

/// Params for `get_biometric_verification_status` (migration 0080).
struct BiometricVerificationStatusParams: Encodable, Sendable {
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
    }
}

/// Params for `list_biometric_verifications` (migration 0080). The Click is the caller's
/// ENTITLEMENT to read the detail, not a filter — the rows returned span every Click.
struct ListBiometricVerificationsParams: Encodable, Sendable {
    var personID: UUID
    var clickID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
        case clickID = "p_click_id"
    }
}

/// `get_biometric_verification_status(p_person_id)` — the GLOBAL verified tick for one biometric,
/// for the badge on a roster row. Readable by the person's guardian or any active member of a
/// Click the person is opted into.
///
/// Deliberately carries NO validator identity. That is the spec's scoped-surfacing rule: the tick
/// is global, but the "who vouched" detail is admin-only, so one Click's parents never quietly
/// learn which OTHER school validated a child. For the detail, see `BiometricVerificationRow`.
struct BiometricVerificationStatusRow: Decodable, Sendable, Identifiable, Equatable {
    let personID: UUID
    /// True once at least one 'verified' vouch exists, anywhere. A later not-confirmed does NOT
    /// silently drop the tick — how multiple validations compose is an open item in the design
    /// spec, so the RPC reports both this and `lastDecision` rather than pre-judging it.
    let isVerified: Bool
    /// When the most recent 'verified' vouch was made; `nil` if never verified.
    let verifiedAt: Date?
    /// The most recent decision of any kind — so a subsequent not-confirmed is visible.
    let lastDecision: BiometricVerificationDecision?
    let lastConfidenceBucket: BiometricConfidenceBucket?
    /// How many vouches (of any decision) exist on this biometric.
    let verificationCount: Int

    var id: UUID { personID }

    enum CodingKeys: String, CodingKey {
        case personID = "person_id"
        case isVerified = "is_verified"
        case verifiedAt = "verified_at"
        case lastDecision = "last_decision"
        case lastConfidenceBucket = "last_confidence_bucket"
        case verificationCount = "verification_count"
    }
}

/// One vouch WITH the validator identity — `list_biometric_verifications`, for admins and the
/// controller evidence view (#782).
///
/// `validatorAccountID` is an account id, not a name: the readable validator name and Click name
/// are E2EE ciphertext elsewhere (0023 / 0027) and resolve CLIENT-side for a reader holding the
/// group key. The server never holds a readable validator or school name.
struct BiometricVerificationRow: Decodable, Sendable, Identifiable, Equatable {
    let id: UUID
    let personID: UUID
    /// Who vouched. Resolve to a name client-side; never broadcast to plain members.
    let validatorAccountID: UUID
    /// The Click they vouched under — the "org" half of "validator name + org". `nil` if that
    /// Click has since been deleted: the receipt outlives it (the vouch is global per biometric).
    let validatedViaClickID: UUID?
    let decision: BiometricVerificationDecision
    let confidenceBucket: BiometricConfidenceBucket
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case personID = "person_id"
        case validatorAccountID = "validator_account_id"
        case validatedViaClickID = "validated_via_click_id"
        case decision
        case confidenceBucket = "confidence_bucket"
        case createdAt = "created_at"
    }
}

// ===========================================================================
// MARK: - BEGIN Wave-1 #818 — school-admin verified-email read (guardian binding)
//
// Localized block (sibling slices #812/#813/#814 edit this same file — keep additions inside these
// fences). Row types for `get_click_member_verified_emails` (migration 0081 / ADR-0046 / #818,
// guardian-binding spec §5.2).
//
// HELD FOR FOUNDER SIGN-OFF. `verifiedEmail` is the ONLY plaintext PII anywhere in this layer — the
// named, disclosed exception to "myClick stores no contact PII". It is read on demand from the auth
// layer, scoped to a SCHOOL Click's admin, and PERSISTED NOWHERE: do not cache it, do not write it to
// the local store, do not log it. Every NAME on these rows stays E2EE ciphertext, as everywhere else.
// ===========================================================================

/// One child a member guards who is APPROVED into the Click's recognition roster — an element of
/// `MemberVerifiedEmailRow.guardedChildren` (the `guarded_children` jsonb array, migration 0081).
///
/// Bare (un-prefixed) field names: these are jsonb-object keys, not RPC parameters — the same
/// convention the other nested jsonb element types follow.
///
/// The crypto is identical to `RecognisedPersonRow` (migration 0028): the child's name is sealed
/// under the child's content key, and that content key is returned wrapped under the Click's group
/// key. The admin holds the group key (they are an active member), so they unwrap the content key and
/// open the name on-device. The server returns no readable name — only the email is plaintext.
struct GuardedChildRow: Decodable, Sendable, Identifiable, Equatable {
    let personID: UUID
    /// The child's display name as BASE64 CIPHERTEXT (sealed under the child's content key, 0020), or
    /// `nil` for an unconverted legacy row. Decrypt via `wrappedContentKeyBase64` + the held group key.
    /// A `nil`/undecryptable name fails closed to a neutral placeholder — never a leaked name.
    let displayNameCiphertextBase64: String?
    /// Derived: the child's name has no ciphertext yet (a legacy plaintext row).
    let nameNeedsBackfill: Bool
    /// The Click group-key version the content key is wrapped under — the admin holds it. `nil` only
    /// for a malformed partial opt-in (no `.group` wrap); the admin then fails closed.
    let groupKeyVersionID: UUID?
    /// The child's content key wrapped under that group-key version (the `.group` wrap the guardian
    /// wrote at opt-in), base64. `nil` for a malformed partial opt-in.
    let wrappedContentKeyBase64: String?
    /// When the child was opted into this Click, as the raw ISO-8601 string Postgres serialises into
    /// the `guarded_children` jsonb. Deliberately NOT a `Date`: this is a NESTED jsonb value, so it
    /// would not go through the top-level date-aware decoding path, and a nested `Date` decode is a
    /// known landmine here. The match UI (#819) formats it; nothing in this layer does date maths.
    let optedInAtISO8601: String?

    var id: UUID { personID }

    enum CodingKeys: String, CodingKey {
        case personID = "person_id"
        case displayNameCiphertextBase64 = "display_name_ciphertext"
        case nameNeedsBackfill = "name_needs_backfill"
        case groupKeyVersionID = "group_key_version_id"
        case wrappedContentKeyBase64 = "wrapped_content_key"
        case optedInAtISO8601 = "opted_in_at"
    }
}

/// One row of `get_click_member_verified_emails(p_click_id)` (migration 0081) — a member of a SCHOOL
/// Click, their VERIFIED account email, and the children they guard in that Click.
///
/// This is myClick's half of the guardian binding (spec §5.2): the school pairs its own record
/// ("this email guards this child") with our verified fact ("this verified-email account controls
/// this child's enrolment"). The match happens on the school's side; we supply the verified half and
/// keep no roster. The read is refused unless the caller is an ADMIN of a SCHOOL Click.
///
/// `Identifiable` via `accountID` so a row drops straight into a `ForEach`.
struct MemberVerifiedEmailRow: Decodable, Sendable, Identifiable, Equatable {
    let accountID: UUID
    /// The member's VERIFIED account email, read on demand from the auth layer — the named PII
    /// exception (ADR-0046). `nil` when the account's email is NOT confirmed: the server returns only
    /// verified addresses and excludes unverified ones, so `nil` means "nothing to match on here",
    /// NOT "no email exists". The member is still listed. Show it, let the admin match it, and drop
    /// it — never persist or log it.
    let verifiedEmail: String?
    /// The member's own display name as BASE64 CIPHERTEXT (sealed under the Click group key, 0027),
    /// or `nil` if not set yet. The admin decrypts it on-device with the held group key.
    let memberNameCiphertextBase64: String?
    /// Monotonic stamp bumped on each `set_member_name` write — lets a reader prefer the newest
    /// re-seal. `nil` until the member first sets a name.
    let memberNameVersion: Int?
    /// The children this member guards who are approved into this Click's roster. EMPTY (never `nil`)
    /// when they guard no one here — the RPC coalesces to `[]`.
    let guardedChildren: [GuardedChildRow]

    var id: UUID { accountID }

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case verifiedEmail = "verified_email"
        case memberNameCiphertextBase64 = "member_name_ciphertext"
        case memberNameVersion = "member_name_version"
        case guardedChildren = "guarded_children"
    }
}

extension MemberVerifiedEmailRow {
    /// Custom wire decode. `guarded_children` decodes-tolerant to `[]` (absent or null ⇒ empty), so a
    /// member who guards nobody, and any pre-migration response shape, both decode without throwing.
    /// Lives in an extension so the struct keeps its synthesized memberwise initializer (the
    /// rigs/tests construct rows by member).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.accountID = try c.decode(UUID.self, forKey: .accountID)
        self.verifiedEmail = try c.decodeIfPresent(String.self, forKey: .verifiedEmail)
        self.memberNameCiphertextBase64 = try c.decodeIfPresent(String.self, forKey: .memberNameCiphertextBase64)
        self.memberNameVersion = try c.decodeIfPresent(Int.self, forKey: .memberNameVersion)
        self.guardedChildren = try c.decodeIfPresent([GuardedChildRow].self, forKey: .guardedChildren) ?? []
    }
}

// MARK: - END Wave-1 #818
// ===========================================================================
