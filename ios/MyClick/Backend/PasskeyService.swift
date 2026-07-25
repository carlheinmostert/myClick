import Foundation
import AuthenticationServices
import UIKit
import Supabase

/// The app's passkey (WebAuthn / FIDO2) surface — registration and sign-in — alongside
/// `AuthService` (ADR-0017, passkey design spec §7). Passkeys are the PRIMARY credential;
/// magic-link (`AuthService.signIn`) stays only as the recovery / bootstrap rail.
///
/// ## How a passkey round-trip works here
///
/// Both ceremonies are a three-step dance: ask the server for options, run the OS passkey
/// UI (Face ID), hand the result back to the server.
///
/// - **Register** (`registerPasskey(email:)`, needs an existing session): the
///   `passkey-register-begin` edge function returns creation options; the OS mints a
///   keypair in the Secure Enclave (Face ID prompt); we send the attestation to
///   `passkey-register-finish`, which stores the public key.
/// - **Sign in** (`signInWithPasskey(email:)`, signed out): `passkey-login-begin` returns
///   assertion options for the account's stored credentials; the OS signs the challenge
///   (Face ID); `passkey-login-finish` verifies it and returns a `token_hash`; we exchange
///   that via `Backend.client.auth.verifyOTP(tokenHash:type:)` for a genuine, refreshable
///   Supabase session, then run the existing provisioning path.
///
/// The relying-party id is the forever domain `myclick.camera` (spec §4); it must match the
/// app's `webcredentials:myclick.camera` associated-domains entitlement and the hosted AASA.
///
/// ## Fail-loud, no silent fallback (CLAUDE.md)
///
/// Every step throws on failure — a missing session, a cancelled Face ID prompt, a server
/// rejection, a malformed response. Nothing is swallowed or silently downgraded to a weaker
/// path. The UI maps the thrown error to a short, public-facing line via `AuthDiagnostics`
/// (the raw error is logged privately, never shown), exactly like `AuthService`.
@MainActor
final class PasskeyService: NSObject {
    /// Errors this service throws. Distinct cases so the UI / diagnostics can tell a user
    /// cancellation from a server rejection from a malformed payload — all fail loud.
    enum PasskeyError: Error {
        /// Registration was attempted without a live session (registration needs one).
        case notSignedIn
        /// The OS passkey UI returned an unexpected credential type or no credential.
        case unexpectedCredential
        /// A base64url field from the server (or to the server) could not be decoded.
        case malformedData
        /// The server returned a non-success / unparseable response from a passkey function.
        case serverRejected
        /// The user cancelled the Face ID / passkey sheet, or the OS reported failure.
        case authorizationFailed(Error)
        /// RECOVERY (spec §5.4): the account lost all its passkeys and a new one can only be
        /// issued after the cooldown elapses. `availableAt` is when it unlocks (nil if the
        /// server didn't supply it). Surfaced from `registerPasskey` so the UI can show the
        /// "add a passkey after <time> / cancel" message instead of a generic failure.
        case recoveryCooldown(availableAt: Date?)
        /// RECOVERY (spec §5.4): the armed recovery was CANCELED (by the owner) and is still
        /// within its window, so a new passkey is blocked until it expires.
        case recoveryCanceled
    }

    /// The account's recovery state, mirrored from `passkey-recovery-status` (spec §5.4).
    enum RecoveryState: Equatable {
        /// No active recovery cooldown.
        case none
        /// A cooldown is running; a new passkey may be added at `availableAt`.
        case cooldown(availableAt: Date?)
        /// The cooldown was canceled (and is still within its window).
        case canceled(availableAt: Date?)
    }

    /// One registered passkey, as returned by `passkey-list` (spec §5.5). The public key is
    /// never sent to the device, so it is not modelled here.
    struct PasskeyInfo: Decodable, Identifiable, Equatable {
        /// The WebAuthn credential id (base64url) — the stable identity used for deletion.
        let credentialID: String
        /// A human label (device name at registration). Nullable.
        let label: String?
        /// The authenticator model id (AAGUID), informational. Nullable.
        let aaguid: String?
        /// The transports the authenticator advertised. Nullable.
        let transports: [String]?
        /// When the passkey was registered.
        let createdAt: Date?
        /// When the passkey was last used to sign in. Nullable until first use.
        let lastUsedAt: Date?

        /// `Identifiable` id — the credential id is unique per row.
        var id: String { credentialID }

        enum CodingKeys: String, CodingKey {
            case credentialID = "credential_id"
            case label
            case aaguid
            case transports
            case createdAt = "created_at"
            case lastUsedAt = "last_used_at"
        }
    }

    private let client: SupabaseClient

    /// The relying-party identifier — the forever passkey domain (spec §4). NEVER change it.
    private static let relyingPartyID = "myclick.camera"

    /// The JSON decoder for passkey EDGE-FUNCTION responses.
    ///
    /// The Supabase Functions client's default decoder is a plain `JSONDecoder()`
    /// (`.deferredToDate`, which decodes a `Date` from a NUMBER) — UNLIKE the database /
    /// PostgREST decoder, which is date-aware. Passkey replies that carry ISO-8601 timestamps
    /// (`passkey-list`'s `created_at` / `last_used_at`) therefore fail to decode under the
    /// default, silently emptying the passkey-management list (the "No passkeys yet" bug even
    /// with a registered key). Reuse the framework's own date-aware decoder so they parse.
    nonisolated static let functionsDecoder: JSONDecoder = PostgrestClient.Configuration.jsonDecoder

    /// Holds the in-flight `ASAuthorizationController` continuation while the OS sheet is up.
    /// Exactly one ceremony runs at a time (the UI disables its controls while working).
    private var activeContinuation: CheckedContinuation<ASAuthorizationCredential, Error>?

    init(client: SupabaseClient = Backend.client) {
        self.client = client
        super.init()
    }

    // MARK: - Registration (needs an existing session)

    /// Register a new passkey for the signed-in account (spec §5.2). Requires a live session.
    ///
    /// Calls `passkey-register-begin`, builds a platform registration request from the returned
    /// options, runs the OS passkey UI (Face ID mints the keypair in the Secure Enclave), then
    /// sends the attestation to `passkey-register-finish`. Throws on any failure.
    func registerPasskey(email: String) async throws {
        guard await currentSessionExists() else { throw PasskeyError.notSignedIn }

        // 1. Ask the server for registration options (authenticated — the SDK attaches the JWT).
        //    register-begin may instead REFUSE with a recovery gate (spec §5.4) when the account
        //    lost all its passkeys: HTTP 425 recovery_cooldown or 403 recovery_canceled. We map
        //    those to typed errors the UI can present calmly, rather than a generic failure.
        let options: RegistrationOptions
        do {
            options = try await invoke("passkey-register-begin", body: EmptyBody())
        } catch let error as FunctionsError {
            if let recovery = Self.recoveryError(from: error) { throw recovery }
            throw error
        }

        // 2. Build the platform registration request.
        guard let challenge = Self.base64urlDecode(options.challenge),
              let userID = Self.base64urlDecode(options.user.id) else {
            throw PasskeyError.malformedData
        }
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(
            relyingPartyIdentifier: Self.relyingPartyID)
        let request = provider.createCredentialRegistrationRequest(
            challenge: challenge,
            name: email,
            userID: userID)

        // 3. Run the OS UI and capture the attestation.
        let credential = try await runAuthorization(for: request)
        guard let reg = credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration else {
            throw PasskeyError.unexpectedCredential
        }

        // 4. Send the attestation to the finish function. Default the label to the device name
        //    (e.g. "Carl's iPhone") so the passkey-management list is human-readable (spec §5.5).
        let attestation = RegistrationResponseJSON(
            id: Self.base64urlEncode(reg.credentialID),
            rawId: Self.base64urlEncode(reg.credentialID),
            type: "public-key",
            response: .init(
                clientDataJSON: Self.base64urlEncode(reg.rawClientDataJSON),
                attestationObject: Self.base64urlEncode(reg.rawAttestationObject ?? Data())),
            clientExtensionResults: .init())
        let _: OkResponse = try await invoke(
            "passkey-register-finish",
            body: RegisterFinishBody(attestation: attestation, label: Self.defaultPasskeyLabel))
    }

    /// The default label for a newly-registered passkey — the device name, so the management
    /// list reads "Carl's iPhone" rather than a bare credential id (spec §5.5). Falls back to a
    /// generic "iPhone" if the device name is somehow empty.
    private static var defaultPasskeyLabel: String {
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "iPhone" : name
    }

    // MARK: - Sign in (signed out)

    /// Sign in with a passkey (spec §5.3). The device is signed out.
    ///
    /// Calls `passkey-login-begin` with the email, builds an assertion request from the returned
    /// options, runs the OS passkey UI (Face ID unlocks the private key + signs the challenge),
    /// sends the assertion to `passkey-login-finish`, exchanges the returned `token_hash` for a
    /// real session via `verifyOTP(tokenHash:type:)`, then runs provisioning. Throws on failure.
    ///
    /// On success the caller refreshes the shared `AuthSessionModel` (which provisions the
    /// account) — the same seam every other sign-in path uses.
    func signInWithPasskey(email: String) async throws {
        // 1. Ask the server for assertion options.
        let options: AuthenticationOptions = try await invoke(
            "passkey-login-begin",
            body: LoginBeginBody(email: email))

        guard let challenge = Self.base64urlDecode(options.challenge) else {
            throw PasskeyError.malformedData
        }

        // 2. Build the assertion request (optionally constrained to the allowed credentials).
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(
            relyingPartyIdentifier: Self.relyingPartyID)
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        if let allowed = options.allowCredentials, !allowed.isEmpty {
            request.allowedCredentials = allowed.compactMap { entry in
                Self.base64urlDecode(entry.id).map {
                    ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0)
                }
            }
        }

        // 3. Run the OS UI and capture the assertion.
        let credential = try await runAuthorization(for: request)
        guard let assertion = credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else {
            throw PasskeyError.unexpectedCredential
        }

        // 4. Send the assertion to the finish function and receive the session-mint token.
        let assertionJSON = AuthenticationResponseJSON(
            id: Self.base64urlEncode(assertion.credentialID),
            rawId: Self.base64urlEncode(assertion.credentialID),
            type: "public-key",
            response: .init(
                clientDataJSON: Self.base64urlEncode(assertion.rawClientDataJSON),
                authenticatorData: Self.base64urlEncode(assertion.rawAuthenticatorData),
                signature: Self.base64urlEncode(assertion.signature),
                userHandle: assertion.userID.map { Self.base64urlEncode($0) }),
            clientExtensionResults: .init())
        let mint: SessionMint = try await invoke(
            "passkey-login-finish",
            body: LoginFinishBody(assertion: assertionJSON))

        // 5. Exchange the magiclink token hash for a real, refreshable session (spec §8).
        //    `verifyOTP(tokenHash:type:)` is the supabase-swift path that turns the
        //    server-minted token into a first-class GoTrue session the SDK persists + refreshes.
        try await client.auth.verifyOTP(tokenHash: mint.tokenHash, type: .email)
    }

    // MARK: - Passkey management (needs an existing session) — spec §5.5

    /// List the signed-in account's registered passkeys (spec §5.5). The server never returns
    /// the public key, only the management metadata (label, last-used, model, transports).
    func listPasskeys() async throws -> [PasskeyInfo] {
        let response: PasskeyListResponse = try await invoke("passkey-list", body: EmptyBody())
        return response.passkeys
    }

    /// Delete one of the signed-in account's passkeys by its credential id (spec §5.5). Returns
    /// the number of credentials the account has LEFT, so the UI can reflect the new state (and
    /// the management view warns before the delete that empties the account).
    @discardableResult
    func deletePasskey(credentialId: String) async throws -> Int {
        let response: PasskeyDeleteResponse = try await invoke(
            "passkey-delete",
            body: PasskeyDeleteBody(credential_id: credentialId))
        return response.remaining
    }

    // MARK: - Recovery (spec §5.4)

    /// The account's current recovery state (spec §5.4), read from `passkey-recovery-status`.
    /// Used by the set-up-passkey screen to show the cooldown message + cancel affordance.
    func recoveryStatus() async throws -> RecoveryState {
        let response: RecoveryStatusResponse = try await invoke(
            "passkey-recovery-status",
            method: .get,
            body: EmptyBody())
        let availableAt = response.available_at.flatMap(Self.parseISODate)
        switch response.state {
        case "cooldown": return .cooldown(availableAt: availableAt)
        case "canceled": return .canceled(availableAt: availableAt)
        default: return .none
        }
    }

    /// Self-cancel the armed recovery for the signed-in account (spec §5.4) — the in-app
    /// equivalent of tapping the email cancel link. Idempotent.
    func cancelRecovery() async throws {
        let _: OkResponse = try await invoke(
            "passkey-recovery-status",
            body: RecoveryCancelActionBody(action: "cancel"))
    }

    /// Map a `FunctionsError.httpError` from `passkey-register-begin` to a typed recovery error
    /// (spec §5.4) when the body carries one, else nil (a real failure the caller rethrows). The
    /// 425 `recovery_cooldown` body carries `available_at`; 403 is `recovery_canceled`.
    private static func recoveryError(from error: FunctionsError) -> PasskeyError? {
        guard case let .httpError(_, data) = error,
              let body = try? JSONDecoder().decode(RecoveryGateBody.self, from: data) else {
            return nil
        }
        switch body.error {
        case "recovery_cooldown":
            return .recoveryCooldown(availableAt: body.available_at.flatMap(parseISODate))
        case "recovery_canceled":
            return .recoveryCanceled
        default:
            return nil
        }
    }

    /// Parse an ISO-8601 timestamp (with fractional seconds, as Postgres emits) from the server.
    private static func parseISODate(_ s: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }

    // MARK: - ASAuthorization plumbing

    /// Run an `ASAuthorizationController` for the given request and await its single result,
    /// bridging the delegate callbacks into async/await. Throws `authorizationFailed` on the OS
    /// error path (including user cancellation) — fail loud.
    private func runAuthorization(
        for request: ASAuthorizationRequest
    ) async throws -> ASAuthorizationCredential {
        try await withCheckedThrowingContinuation { continuation in
            self.activeContinuation = continuation
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    private func currentSessionExists() async -> Bool {
        (try? await client.auth.session) != nil
    }

    /// Invoke an edge function with a JSON body and decode its JSON response. Centralises the
    /// `functions.invoke` call so every passkey function uses the same path (the SDK attaches
    /// the session JWT automatically when one exists — required by the register-* functions).
    private func invoke<Body: Encodable, Result: Decodable>(
        _ name: String,
        body: Body
    ) async throws -> Result {
        try await invoke(name, method: .post, body: body)
    }

    /// Invoke variant that lets the caller pick the HTTP method. GET carries no body (the
    /// recovery-status read is a GET); POST sends the encoded body as before.
    private func invoke<Body: Encodable, Result: Decodable>(
        _ name: String,
        method: FunctionInvokeOptions.Method,
        body: Body
    ) async throws -> Result {
        let options = method == .get
            ? FunctionInvokeOptions(method: .get)
            : FunctionInvokeOptions(method: method, body: body)
        return try await client.functions.invoke(name, options: options, decoder: Self.functionsDecoder)
    }

    // MARK: - base64url helpers
    //
    // WebAuthn wire fields are base64url with no padding; the Apple APIs hand us / take raw
    // `Data`. These convert at the boundary.

    static func base64urlEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64urlDecode(_ string: String) -> Data? {
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = s.count % 4
        if pad > 0 { s += String(repeating: "=", count: 4 - pad) }
        return Data(base64Encoded: s)
    }
}

// MARK: - Delegate conformances

extension PasskeyService: ASAuthorizationControllerDelegate {
    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        let continuation = activeContinuation
        activeContinuation = nil
        continuation?.resume(returning: authorization.credential)
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        let continuation = activeContinuation
        activeContinuation = nil
        continuation?.resume(throwing: PasskeyService.PasskeyError.authorizationFailed(error))
    }
}

extension PasskeyService: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        // The key window the OS anchors the passkey sheet to. Falls back to a fresh anchor if
        // (unexpectedly) no window is connected, so the call never crashes on a nil anchor.
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}

// MARK: - Wire types
//
// Minimal Codable mirrors of the WebAuthn JSON the edge functions speak. We model only the
// fields the round-trip uses; unknown fields in the begin responses are ignored by the decoder.

/// Empty request body for `passkey-register-begin`.
private struct EmptyBody: Encodable {}

/// `{ ok: true }` from `passkey-register-finish`.
private struct OkResponse: Decodable { let ok: Bool }

/// `{ token_hash, type }` from `passkey-login-finish` — the session-mint token (spec §8).
private struct SessionMint: Decodable {
    let tokenHash: String
    let type: String
    enum CodingKeys: String, CodingKey {
        case tokenHash = "token_hash"
        case type
    }
}

private struct LoginBeginBody: Encodable { let email: String }
private struct LoginFinishBody: Encodable { let assertion: AuthenticationResponseJSON }
private struct RegisterFinishBody: Encodable {
    let attestation: RegistrationResponseJSON
    let label: String?
}

// --- Slice D: management + recovery wire types (spec §5.4 / §5.5) ----------------------

/// `{ passkeys: [...] }` from `passkey-list`.
private struct PasskeyListResponse: Decodable { let passkeys: [PasskeyService.PasskeyInfo] }

/// `{ credential_id }` body for `passkey-delete`.
private struct PasskeyDeleteBody: Encodable { let credential_id: String }

/// `{ ok, remaining }` from `passkey-delete`.
private struct PasskeyDeleteResponse: Decodable { let ok: Bool; let remaining: Int }

/// `{ action }` body for `passkey-recovery-status` POST (self-cancel).
private struct RecoveryCancelActionBody: Encodable { let action: String }

/// `{ state, available_at? }` from `passkey-recovery-status` GET.
private struct RecoveryStatusResponse: Decodable {
    let state: String
    let available_at: String?
}

/// The recovery-gate body from `passkey-register-begin` (425 / 403): `{ error, available_at? }`.
private struct RecoveryGateBody: Decodable {
    let error: String
    let available_at: String?
}

/// `PublicKeyCredentialCreationOptionsJSON` (subset) — the registration options begin returns.
private struct RegistrationOptions: Decodable {
    struct User: Decodable { let id: String }
    let challenge: String
    let user: User
}

/// `PublicKeyCredentialRequestOptionsJSON` (subset) — the assertion options login-begin returns.
private struct AuthenticationOptions: Decodable {
    struct AllowCredential: Decodable { let id: String }
    let challenge: String
    let allowCredentials: [AllowCredential]?
}

/// `RegistrationResponseJSON` (subset) — the attestation we send to register-finish.
private struct RegistrationResponseJSON: Encodable {
    struct Response: Encodable {
        let clientDataJSON: String
        let attestationObject: String
    }
    struct Extensions: Encodable {}
    let id: String
    let rawId: String
    let type: String
    let response: Response
    let clientExtensionResults: Extensions
}

/// `AuthenticationResponseJSON` (subset) — the assertion we send to login-finish.
private struct AuthenticationResponseJSON: Encodable {
    struct Response: Encodable {
        let clientDataJSON: String
        let authenticatorData: String
        let signature: String
        let userHandle: String?
    }
    struct Extensions: Encodable {}
    let id: String
    let rawId: String
    let type: String
    let response: Response
    let clientExtensionResults: Extensions
}
