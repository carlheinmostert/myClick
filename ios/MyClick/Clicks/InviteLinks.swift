import Foundation

/// Build + parse the Click invite deep-link, and compose the two-link share message.
/// Pure (no SwiftUI) so it is unit-testable.
///
/// **Server-blind names in the LINK, not the DB.** `peek_invite` deliberately returns only a
/// derived id-stub placeholder for the Click name (the real name is sealed under the group key the
/// invitee does NOT hold), and the join link historically carried only the token — so the preview
/// could never name the Click or the inviter. The fix is to carry the Click name + the inviter's
/// display name in the LINK itself (the `&c=` / `&i=` params). A `myclick://` link's query never
/// reaches myClick's server — the inviter is choosing to tell the invitee these two strings
/// out-of-band — so this stays server-blind: no plaintext name ever touches our backend. The
/// inviter's app already holds both in cleartext (it's a member, so it holds the group key and the
/// real Click name; and it knows its own display name locally), so it just reads them and embeds them.
///
/// Backward-compatible: an older link with only `?code=<token>` still parses (the names come back
/// `nil`, and the join sheet falls back to its name-free, kind-framed copy).
enum InviteLinks {
    /// PLACEHOLDER — the real App Store URL is unknown until the app is published.
    /// myclick.camera is the registered domain (see brand notes).
    static let installURL = URL(string: "https://myclick.camera")!

    /// The two name params a link may carry alongside the token.
    static let clickNameParam = "c"
    static let inviterNameParam = "i"

    /// What a parsed invite URL yields: always a token, and — when the link was built by a current
    /// app — the Click name and the inviter's display name the previewer can show *before* joining.
    /// Both names are optional so an old (token-only) link still produces a usable context.
    struct Context: Equatable {
        let token: String
        let clickName: String?
        let inviterName: String?
    }

    /// The app-link an invitee taps once installed.
    ///
    /// `<scheme>://join?code=<token>` always; plus `&c=<clickName>` / `&i=<inviterName>` when the
    /// inviter chooses to name the Click and themselves (the default — the share path supplies both).
    /// The scheme is the app's OWN registered scheme (`Bundle.appURLScheme`): the production build
    /// mints `myclick://join?…`, the Debug/.dev build `myclickdev://join?…`. So a link a tester
    /// shares from the .dev app re-opens the .dev app, not production — the same flavour-isolation the
    /// per-config URL scheme buys us. Names are base64url-encoded UTF-8 so spaces, punctuation, and
    /// unicode survive the round-trip without percent-encoding ambiguity. Passing `nil` for a name
    /// omits its param (keeps old-link shape for tests / callers that don't have a name).
    static func joinURL(token: String, clickName: String? = nil, inviterName: String? = nil) -> URL {
        var c = URLComponents()
        c.scheme = Bundle.appURLScheme
        c.host = "join"
        var items = [URLQueryItem(name: "code", value: token)]
        if let clickName, let enc = base64urlEncode(clickName) {
            items.append(URLQueryItem(name: clickNameParam, value: enc))
        }
        if let inviterName, let enc = base64urlEncode(inviterName) {
            items.append(URLQueryItem(name: inviterNameParam, value: enc))
        }
        c.queryItems = items
        return c.url!
    }

    /// Extract just the invite token from an incoming URL, or nil if it isn't a join link.
    /// Kept for the call sites that only need the token (the app's `onOpenURL` routing guard).
    static func token(from url: URL) -> String? {
        context(from: url)?.token
    }

    /// Parse a join link into its token + (optional) link-carried Click name and inviter name.
    /// Returns nil if the URL isn't a `<scheme>://join?code=…` link at all. A malformed or absent
    /// name param decodes to `nil` (fail-soft — never throws, never surfaces a half-decoded string):
    /// the preview then falls back to its name-free copy rather than showing garbage.
    ///
    /// The scheme must be the app's OWN registered scheme (`Bundle.appURLScheme`) — `myclick` for the
    /// production build, `myclickdev` for the .dev build. Each flavour parses only the links it would
    /// itself mint; an `https://` (or foreign-scheme) URL is rejected just as before. The OS only ever
    /// hands the app links for a scheme it registered, so in practice the inbound scheme always matches;
    /// checking it keeps the parser honest and total.
    static func context(from url: URL) -> Context? {
        guard url.scheme == Bundle.appURLScheme, url.host == "join",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let token = items.first(where: { $0.name == "code" })?.value, !token.isEmpty
        else { return nil }
        let clickName = items.first(where: { $0.name == clickNameParam })?.value.flatMap(base64urlDecode)
        let inviterName = items.first(where: { $0.name == inviterNameParam })?.value.flatMap(base64urlDecode)
        return Context(token: token, clickName: clickName, inviterName: inviterName)
    }

    /// The message the admin shares — both links + plain context. Founder voice.
    ///
    /// The app-link carries the Click name and (when known) the inviter's display name, so the
    /// invitee's preview can name both before they join (server-blind — see the type doc). Supplying
    /// `inviterName: nil` simply omits the inviter from the link; the Click name is always carried.
    static func shareMessage(token: String, clickName: String, inviterName: String? = nil) -> String {
        let join = joinURL(token: token, clickName: clickName, inviterName: inviterName)
        return """
        You're invited to join \(clickName) on myClick.

        Don't have the app yet? Install it: \(installURL.absoluteString)
        Already have it? Open this to join: \(join.absoluteString)
        """
    }

    // MARK: - base64url (RFC 4648 §5, no padding)

    /// Encode a string's UTF-8 as URL-safe base64 (no `+` `/` `=`), or nil if it has no UTF-8 form
    /// (unreachable for a Swift `String`, but kept total so callers never force-unwrap).
    static func base64urlEncode(_ s: String) -> String? {
        guard let data = s.data(using: .utf8) else { return nil }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decode URL-safe base64 back to a string, re-padding first. Returns nil on any malformed input
    /// or non-UTF-8 bytes (fail-soft — the caller treats nil as "no name carried").
    static func base64urlDecode(_ s: String) -> String? {
        var b64 = s.replacingOccurrences(of: "-", with: "+")
                   .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder != 0 { b64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: b64), let out = String(data: data, encoding: .utf8) else { return nil }
        return out
    }
}
