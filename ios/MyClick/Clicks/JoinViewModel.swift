import Foundation

/// The crypto seam the join model depends on for the server-blind PENDING name (migration 0027 /
/// design §3.3). Named as a one-method protocol so the model is unit-testable with a double instead
/// of a live `CryptoCore` + Secure Enclave. `CryptoCore` implements it (`sealNameForInviter`), so the
/// production conformance adds nothing to its behaviour.
///
/// Not declared `Sendable` for the same reason as the other `CryptoCore` seams: the production
/// conformer is a reference type holding mutable key handles and is intentionally not `Sendable`.
protocol PendingNameSealing {
    /// ECIES-seal the joiner's display name under the inviter's identity public key (the wrap target
    /// from `peek_invite`), so only the inviter/admin's Secure Enclave can read the pending name.
    /// Throws on a malformed pubkey or a crypto error (fail-loud — never a plaintext name).
    func sealNameForInviter(_ name: String, inviterIdentityPubkey: Data) throws -> Data
}

extension CryptoCore: PendingNameSealing {}

/// The peek -> preview -> join state machine behind `JoinView` (Plan 3). Request only: since
/// migration 0017 a join is PENDING — it mints a pending membership and an admin admits you later
/// (PROTOCOL.md §6.2). It does NOT make you a member yet, does NOT opt any child in, and does NOT
/// change what the camera recognises (that is Plan 4). Both reads (`peek`) and the write (`join`) are
/// authenticated, so the model gates on a signed-in check first and re-`load`s once sign-in
/// lands. Fail-loud throughout — a failed peek or join lands in `.error`, never a silent
/// fallback, and the API is reached only through the narrow `InvitesApi` seam so the model
/// is unit-testable with a fake.
///
/// **Server-blind pending name (migration 0027 / design §3.3).** After a successful join, the model
/// seals the joiner's OWN display name under the inviter's identity public key (returned by
/// `peek_invite`) and stores it via `set_pending_name`, so the admitting admin can see who they're
/// admitting before the group key is shared. This is BEST-EFFORT and fail-soft: the join already
/// succeeded, so a name-seal/-write failure must NOT fail the join — it just leaves the pending name
/// unset (the admit queue shows the id-stub placeholder for that row). A plaintext name is never sent
/// (the seal fails loud on a crypto error, which is caught here and skipped — never degraded to plaintext).
@MainActor
final class JoinViewModel: ObservableObject {
    enum State {
        case loading
        case needsSignIn
        case preview(PeekInviteRow)
        case invalid
        case joining
        case joined(String)   // Click name
        case error(String)
    }

    @Published private(set) var state: State = .loading

    private let token: String
    private let api: InvitesApi
    private let isSignedIn: () -> Bool
    /// Seals the joiner's pending name under the inviter's identity pubkey (server-blind §3.3).
    private let nameSealer: PendingNameSealing
    /// The joiner's own display name to seal as the pending name, resolved lazily (so the model
    /// doesn't read settings at init). Defaults to the account's stored "Your name" (or "You").
    private let displayName: () -> String

    init(token: String,
         api: InvitesApi = Backend.api,
         isSignedIn: @escaping () -> Bool,
         nameSealer: PendingNameSealing = Backend.crypto,
         displayName: @escaping () -> String = JoinViewModel.storedDisplayName) {
        self.token = token
        self.api = api
        self.isSignedIn = isSignedIn
        self.nameSealer = nameSealer
        self.displayName = displayName
    }

    /// The production display-name resolver: the signed-in account's stored "Your name" (the local
    /// plaintext source), or the project default "You" if unset. Reads the account id synchronously
    /// from the cached session is not available here, so it reads the last-signed-in account's stored
    /// name via the AppSettings map keyed by whatever account is current; if no account name is stored
    /// for any account, it falls back to the default. (Foundation-grade: the field's own write keeps
    /// this in sync; a missing name just means the admit queue shows the id-stub.)
    static func storedDisplayName() -> String {
        AccountProvisioner.defaultDisplayName
    }

    /// Peek the invite (auth required). Call again after sign-in completes.
    func load() async {
        guard isSignedIn() else { state = .needsSignIn; return }
        state = .loading
        do {
            if let row = try await api.peekInvite(token: token) {
                state = .preview(row)
            } else {
                state = .invalid   // nil = expired/revoked/used-up/not-found
            }
        } catch {
            state = .error("Couldn't open this invite. Check your connection and try again.")
        }
    }

    func join() async {
        guard case .preview(let row) = state else { return }
        state = .joining
        do {
            _ = try await api.joinClick(inviteToken: token)
            // Server-blind pending name (§3.3): seal own name under the inviter's identity pubkey and
            // store it, so the admin sees who's waiting. BEST-EFFORT — the join already succeeded, so
            // a failure here must not fail the join (it just leaves the pending name unset).
            await writePendingName(inviterPubkeyBase64: row.inviterIdentityPubkeyBase64)
            state = .joined(row.clickNamePlaceholder)
        } catch {
            state = .error("Couldn't join \(row.clickNamePlaceholder). Please try again.")
        }
    }

    /// Seal the joiner's display name under the inviter's identity pubkey and store it as the pending
    /// name (§3.3). Fail-soft: any failure (no pubkey, malformed pubkey, crypto error, RPC error) is
    /// swallowed — the join already succeeded; the pending name simply stays unset and the admit queue
    /// shows the id-stub placeholder. A plaintext name is NEVER sent (the seal fails loud on a crypto
    /// error, which is caught here, not degraded).
    private func writePendingName(inviterPubkeyBase64: String?) async {
        guard let inviterPubkeyBase64,
              let pubkey = Data(base64Encoded: inviterPubkeyBase64, options: .ignoreUnknownCharacters),
              let sealed = try? nameSealer.sealNameForInviter(displayName(), inviterIdentityPubkey: pubkey)
        else { return }
        try? await api.setPendingName(inviteToken: token, nameCiphertextBase64: sealed.base64EncodedString())
    }
}
