import Foundation
import os
import Supabase

/// Auth/provisioning diagnostics: one shared logger and the single mapping from a raw
/// thrown error to a short, public-facing message.
///
/// Why this exists (CLAUDE.md "privacy is the product"):
///
///   * **Nothing token-bearing reaches a log sink.** The auth round-trip carries Supabase
///     access/refresh tokens in the magic-link callback URL's query. We never log that URL
///     (or any redirect/callback URL). We log the *error* only — and never a URL — so the
///     device console, Xcode logs, and crash reports can't capture a live credential.
///   * **The UI shows a small, fixed set of messages, not raw error text.** A backend error's
///     `localizedDescription` can surface RPC names, internal field names, or SQL fragments.
///     Showing that verbatim leaks the schema and confuses the user. Instead the UI gets one
///     of a handful of plain-English lines; the *full* technical error is logged internally
///     (here, privately) for diagnosis.
///
/// Fail-loud is preserved: the caller still surfaces a clear, visible error and a retry path —
/// it just shows a curated message instead of the raw one. Nothing is swallowed or softened to
/// silence.
enum AuthDiagnostics {
    /// The shared logger for the auth/provisioning surface. Matches the codebase's
    /// `Logger(subsystem:category:)` convention; backend (not camera) subsystem.
    static let log = Logger(subsystem: "backend.myclick", category: "auth")

    /// Which user action produced the error, so the public message fits the context.
    enum Context {
        /// Passkey sign-in, magic-link send, or the magic-link callback exchange.
        case signIn
        /// Account creation (e.g. a first magic-link bootstrap that mints the account).
        case createAccount
        /// The Slice-0 account provisioning step (mint keys + `create_account`).
        case provisioning
        /// Registering a passkey for the signed-in account (spec §5.2).
        case registerPasskey
        /// Signing out.
        case signOut
        /// Back-filling already-enrolled people into the family Click's cloud roster
        /// (`RosterCloudBackfill`). NOT account provisioning: the account is already set up, and
        /// the reason this context exists is that borrowing `.provisioning` actively misled —
        /// see its note below.
        case rosterBackfill

        /// The public-facing line for this context. A small, fixed vocabulary — no raw error
        /// text, no backend names. Connectivity is called out separately (see `message(for:)`).
        var failureMessage: String {
            switch self {
            case .signIn:
                return "Sign-in failed — please try again."
            case .createAccount:
                return "Couldn't create your account — please try again."
            case .provisioning:
                // NOTE the "check your connection" here breaks this property's own rule two lines
                // up — connectivity is supposed to be called out separately by `message(for:)`,
                // which reaches this line ONLY when the error is NOT a URLError. So a non-network
                // failure sends the user to check their network. That misdirection is what hid
                // AF79 (a PostgREST 404 from a migration staging never got) behind "check your
                // connection" for days. Left as-is here only because this string is the sign-in
                // surface's and changing it is not this fix's business; it wants its own item.
                return "Couldn't set up your account — check your connection and try again."
            case .registerPasskey:
                return "Couldn't set up your passkey — please try again."
            case .signOut:
                return "Couldn't sign out — please try again."
            case .rosterBackfill:
                // Reads inside RosterCloudBackfill's sentence: "Couldn't add Ana (REASON), Bo
                // (REASON) to your family Click yet." So it is a fragment, lowercase, no full
                // stop — and it does NOT guess at the cause. It never claims a network fault it
                // has not established; `message(for:)` still substitutes the connectivity line
                // when the error genuinely IS a URLError.
                return "we couldn't save them to the cloud"
            }
        }
    }

    /// Map a raw thrown error to a short, public-facing message — and log the full technical
    /// error internally for diagnosis.
    ///
    /// The internal log line carries the localized description and the error type, which can
    /// name backend internals — that is fine in a private log, and it is the place to look when
    /// a user reports a failure. It deliberately never includes a URL, so no token can ride
    /// along (see the type doc). The returned string is safe to show in the UI.
    ///
    /// - Parameters:
    ///   - error: the thrown error (Supabase / URLError / crypto bootstrap, etc.).
    ///   - context: the user action that failed, picking the right public message.
    /// - Returns: a short, plain-English message safe for the UI.
    static func userFacingMessage(for error: Error, context: Context) -> String {
        // Internal diagnosis only. `.error` level; `privacy: .private` keeps the (possibly
        // schema-revealing) description out of any sink that redacts private values, while
        // still recording it for an attached debugger / sysdiagnose. No URL is ever logged.
        log.error("auth failure [\(String(describing: context), privacy: .public)]: \(error.localizedDescription, privacy: .private) (type \(String(reflecting: type(of: error)), privacy: .public))")

        // Connectivity is the one distinction worth surfacing to the user across contexts:
        // "check your connection" is actionable. Everything else gets the context's generic
        // "please try again" line.
        if error is URLError {
            return "Network problem — check your connection and try again."
        }
        return context.failureMessage
    }
}
