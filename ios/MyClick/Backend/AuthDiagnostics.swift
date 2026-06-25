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

    #if MYCLICK_DEVELOPER
    /// DEV-ONLY: the last raw (unredacted) auth/provisioning error, captured so a developer
    /// surface (e.g. the premises diagnostic overlay) can read it back. The real error is logged
    /// `privacy: .private` (redacted on-device) and device-log collection needs root, so on a
    /// developer build we keep the full string here to diagnose a failing enrolment without a
    /// rooted device. Compiled out of production entirely.
    static var lastRawError: String?
    #endif

    /// Which user action produced the error, so the public message fits the context.
    enum Context {
        /// Email + password sign-in, magic-link send, or the magic-link callback exchange.
        case signIn
        /// Email + password account creation.
        case createAccount
        /// The Slice-0 account provisioning step (mint keys + `create_account`).
        case provisioning
        /// Setting / changing the password for the signed-in account.
        case setPassword
        /// Signing out.
        case signOut

        /// The public-facing line for this context. A small, fixed vocabulary — no raw error
        /// text, no backend names. Connectivity is called out separately (see `message(for:)`).
        var failureMessage: String {
            switch self {
            case .signIn:
                return "Sign-in failed — please try again."
            case .createAccount:
                return "Couldn't create your account — please try again."
            case .provisioning:
                return "Couldn't set up your account — check your connection and try again."
            case .setPassword:
                return "Couldn't save your password — please try again."
            case .signOut:
                return "Couldn't sign out — please try again."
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
        let base: String
        if error is URLError {
            base = "Network problem — check your connection and try again."
        } else {
            base = context.failureMessage
        }

        #if MYCLICK_DEVELOPER
        // DEV-ONLY: the private log above is redacted on-device, so on a developer build we capture
        // the full, unredacted error here and append it to the visible alert. Lets a developer read
        // the real error + type straight off the screen (network blip vs RPC/DB vs crypto fault)
        // without a rooted device. Production (no MYCLICK_DEVELOPER) returns `base` unchanged.
        let detail = "[\(context)] \(type(of: error)): \(error.localizedDescription)"
        lastRawError = detail
        return base + "\n\n[dev] \(type(of: error)): \(error.localizedDescription)"
        #else
        return base
        #endif
    }

    /// True iff this error is GoTrue's `same_password` rejection — the 422 you get when you save
    /// a new password identical to the current one ("New password should be different from the old
    /// password"). The set-password screen treats this as a no-op success rather than a failure:
    /// the user asked for a password they already have, so they are, in fact, all set. Matched on
    /// the structured `AuthError.errorCode == .samePassword` rather than the message string, so a
    /// wording change on the backend can't silently break the match.
    static func isSamePassword(_ error: Error) -> Bool {
        guard let authError = error as? AuthError else { return false }
        return authError.errorCode == .samePassword
    }
}
