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

// MARK: - Family 2: Person and enrolment

struct CreatePersonParams: Encodable, Sendable {
    var displayName: String
    /// Distinguishes the holder's own face from a dependent's. Defaults to `false`.
    var isSelf: Bool
    var ageBand: AgeBand

    enum CodingKeys: String, CodingKey {
        case displayName = "p_display_name"
        case isSelf = "p_is_self"
        case ageBand = "p_age_band"
    }

    init(displayName: String, isSelf: Bool = false, ageBand: AgeBand = .unknown) {
        self.displayName = displayName
        self.isSelf = isSelf
        self.ageBand = ageBand
    }
}

struct ReenrollPersonParams: Encodable, Sendable {
    var personID: UUID

    enum CodingKeys: String, CodingKey {
        case personID = "p_person_id"
    }
}

// MARK: - Family 3: Click and membership

struct CreateClickParams: Encodable, Sendable {
    var name: String
    var category: ClickCategory

    enum CodingKeys: String, CodingKey {
        case name = "p_name"
        case category = "p_category"
    }
}

struct CreateInviteParams: Encodable, Sendable {
    var clickID: UUID
    /// When the invite token expires. `nil` lets the RPC default it (now + 7 days).
    var expiry: Date?

    enum CodingKeys: String, CodingKey {
        case clickID = "p_click_id"
        case expiry = "p_expiry"
    }
}

struct JoinClickParams: Encodable, Sendable {
    var inviteToken: String

    enum CodingKeys: String, CodingKey {
        case inviteToken = "p_invite_token"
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
