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
    }

    private let client: SupabaseClient

    /// The relying-party identifier — the forever passkey domain (spec §4). NEVER change it.
    private static let relyingPartyID = "myclick.camera"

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
        let options: RegistrationOptions = try await invoke("passkey-register-begin", body: EmptyBody())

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

        // 4. Send the attestation to the finish function.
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
            body: RegisterFinishBody(attestation: attestation, label: nil))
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
        try await client.functions.invoke(
            name,
            options: FunctionInvokeOptions(method: .post, body: body))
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
