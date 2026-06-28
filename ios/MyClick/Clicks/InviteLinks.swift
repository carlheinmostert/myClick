import Foundation

/// Build + parse the Click invite deep-link, and compose the one-link share message.
/// Pure (no SwiftUI) so it is unit-testable.
///
/// **One universal link.** The share message now carries a single `https://myclick.camera/join?code=…`
/// universal link: the OS routes it to the app when installed (the `applinks:myclick.camera`
/// entitlement + the hosted apple-app-site-association `applinks` block) and to the website when not
/// (the `web/join/` page, which then offers the install). This replaces the old two-link message (an
/// install line + a `myclick://join` line that silently failed when the app was absent). The legacy
/// `myclick://` builder + parser stay for back-compat — the web page's not-installed fallback link and
/// any already-shared old link still work.
///
/// **Server-blind names in the LINK, not the DB.** `peek_invite` deliberately returns only a
/// derived id-stub placeholder for the Click name (the real name is sealed under the group key the
/// invitee does NOT hold), and the join link historically carried only the token — so the preview
/// could never name the Click or the inviter. The fix is to carry the Click name + the inviter's
/// display name in the LINK itself (the `&c=` / `&i=` params). A universal/custom-scheme link's query
/// is chosen by the inviter to tell the invitee these two strings out-of-band; the web page reads them
/// client-side only (no server call) — so this stays server-blind: no plaintext name ever touches our
/// backend. The inviter's app already holds both in cleartext (it's a member, so it holds the group key
/// and the real Click name; and it knows its own display name locally), so it just reads + embeds them.
///
/// Backward-compatible: an older link with only `?code=<token>` still parses (the names come back
/// `nil`, and the join sheet falls back to its name-free, kind-framed copy).
enum InviteLinks {
    /// PLACEHOLDER — the real App Store URL is unknown until the app is published.
    /// myclick.camera is the registered domain (see brand notes).
    static let installURL = URL(string: "https://myclick.camera")!

    /// The universal-link host + path. The OS routes `https://myclick.camera/join?code=…` to the app
    /// (when installed, via the `applinks:myclick.camera` entitlement) and otherwise to the website.
    static let webHost = "myclick.camera"
    static let webJoinPath = "/join"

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
    /// `myclick://join?code=<token>` always; plus `&c=<clickName>` / `&i=<inviterName>` when the
    /// inviter chooses to name the Click and themselves (the default — the share path supplies both).
    /// Names are base64url-encoded UTF-8 so spaces, punctuation, and unicode survive the round-trip
    /// without percent-encoding ambiguity. Passing `nil` for a name omits its param (keeps old-link
    /// shape for tests / callers that don't have a name).
    static func joinURL(token: String, clickName: String? = nil, inviterName: String? = nil) -> URL {
        var c = URLComponents()
        c.scheme = "myclick"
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

    /// The universal join link an invitee taps. Mirrors `joinURL` but as an https link the OS can
    /// route to the app when installed and to the website when not.
    ///
    /// `https://myclick.camera/join?code=<token>` always; plus `&c=<clickName>` / `&i=<inviterName>`
    /// (base64url-encoded UTF-8, exactly as the scheme builder) when the inviter names the Click and
    /// themselves — the default the share path supplies. Passing `nil` for a name omits its param.
    static func webJoinURL(token: String, clickName: String? = nil, inviterName: String? = nil) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = webHost
        c.path = webJoinPath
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
    /// Accepts BOTH the legacy custom scheme (`myclick://join?code=…`) and the https universal link
    /// (`https://myclick.camera/join?code=…`); the query parsing is identical for both. Returns nil if
    /// the URL is neither. A malformed or absent name param decodes to `nil` (fail-soft — never throws,
    /// never surfaces a half-decoded string): the preview then falls back to its name-free copy rather
    /// than showing garbage.
    static func context(from url: URL) -> Context? {
        let isLegacy = url.scheme == "myclick" && url.host == "join"
        let isWeb = url.scheme == "https" && url.host == webHost && url.path == webJoinPath
        guard isLegacy || isWeb,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let token = items.first(where: { $0.name == "code" })?.value, !token.isEmpty
        else { return nil }
        let clickName = items.first(where: { $0.name == clickNameParam })?.value.flatMap(base64urlDecode)
        let inviterName = items.first(where: { $0.name == inviterNameParam })?.value.flatMap(base64urlDecode)
        return Context(token: token, clickName: clickName, inviterName: inviterName)
    }

    /// The message the admin shares — one universal link + plain context. Founder voice.
    ///
    /// It now emits a SINGLE universal link (`https://myclick.camera/join?code=…`): the OS opens the
    /// app if installed, and the website otherwise (which handles the not-installed case — offering the
    /// install and a tap-to-join fallback). No separate install line. The link carries the Click name
    /// and (when known) the inviter's display name, so the invitee's preview can name both before they
    /// join (server-blind — see the type doc). Supplying `inviterName: nil` simply omits the inviter
    /// from the link; the Click name is always carried.
    static func shareMessage(token: String, clickName: String, inviterName: String? = nil) -> String {
        let join = webJoinURL(token: token, clickName: clickName, inviterName: inviterName)
        return """
        You're invited to join \(clickName) on myClick.

        Tap to join: \(join.absoluteString)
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
