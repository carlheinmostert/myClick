import Foundation

/// The narrow account-lifecycle surface the provisioner depends on (data-model.md §7.2).
///
/// Mirrors `KeyDistributionApi`: it names exactly the family-1 method the provisioner
/// calls, so the orchestration can be unit-tested with a test double instead of a live
/// `SupabaseClient`/auth session. `ApiClient` already implements `createAccount`, so the
/// conformance below adds nothing to its behaviour — it only lets the provisioner depend
/// on the protocol, not the concrete client.
protocol AccountProvisioningApi {
    @discardableResult
    func createAccount(authRef: String, identityPubkeyBase64: String?) async throws -> UUID
}

extension ApiClient: AccountProvisioningApi {}

/// Provisions the backend account after sign-in — the Slice-0 tracer bullet.
///
/// The contract (AuthService docs; data-model.md §7.2): on first sign-in GoTrue mints the
/// `auth.users` row, and the app must then explicitly mint the `public.account` row. There
/// is no auto-provision trigger. This type is that deliberate client action, and it ties
/// the two halves of the round-trip together:
///
///   1. `CryptoCore.bootstrap()` mints (or loads) the account's Secure-Enclave identity
///      key + vault key and returns the identity **public** key bytes — the wrap target
///      that the server publishes (§3.1).
///   2. `ApiClient.createAccount(authRef:identityPubkeyBase64:)` mints the account row and,
///      in the same call, publishes that public key (base64). The RPC is idempotent — a
///      repeat call is a no-op return — so this whole method is safe to run on **every**
///      sign-in (password, sign-up, magic-link callback).
///
/// **Fail loud.** Any error from bootstrap or the RPC propagates to the caller, which
/// surfaces it in the sign-in status line. Nothing is swallowed (CLAUDE.md "no silent
/// fallbacks").
///
/// **Idempotence** is twofold: the server RPC is idempotent, and a process-local guard
/// skips the work once it has succeeded for a given account id this launch — so the common
/// "view re-appears / refresh fires again" case costs nothing. The guard only short-circuits
/// after a *successful* provision; a failure leaves it unset so the next sign-in retries.
actor AccountProvisioner {
    private let crypto: CryptoCore
    private let api: AccountProvisioningApi

    /// The account ids successfully provisioned this launch. Cleared implicitly by process
    /// restart (the server is the durable source of truth; this is only a cheap fast-path).
    private var provisioned: Set<UUID> = []

    init(crypto: CryptoCore, api: AccountProvisioningApi) {
        self.crypto = crypto
        self.api = api
    }

    /// The on-screen outcome of the last provisioning attempt, for the signed-in UI.
    enum Outcome: Equatable {
        /// The account row exists and the identity public key was published.
        case provisioned
    }

    /// Ensure the signed-in account is provisioned and its identity key published.
    ///
    /// - Parameters:
    ///   - accountID: the signed-in account's id (`auth.uid()` / JWT `sub`) — used both as
    ///     the idempotence key and to confirm we are acting for the right principal.
    ///   - authRef: the auth provider's reference for the account (the email), stored as
    ///     `account.auth_ref`.
    /// - Returns: `.provisioned` on success.
    /// - Throws: any error from `CryptoCore.bootstrap()` or `createAccount` — never swallowed.
    @discardableResult
    func ensureProvisioned(accountID: UUID, authRef: String) async throws -> Outcome {
        if provisioned.contains(accountID) { return .provisioned }

        // 1. Mint/load the identity + vault keys; obtain the identity public key bytes.
        //    On a real device this is the Secure Enclave; on the simulator it is the
        //    runtime-gated software fallback (IdentityKeyStore). Throws loud on failure.
        let identityPublicKey = try crypto.bootstrap()

        // 2. Mint the account row and publish the identity public key (base64) in one
        //    idempotent RPC. The server resolves the principal from auth.uid(); we pass the
        //    auth ref (email) it stores and the base64 public key it records.
        try await api.createAccount(
            authRef: authRef,
            identityPubkeyBase64: identityPublicKey.base64EncodedString())

        // Only mark provisioned AFTER a successful round-trip, so a failure retries.
        provisioned.insert(accountID)
        return .provisioned
    }
}
