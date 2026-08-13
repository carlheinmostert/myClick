import Foundation

/// Build + parse Organisation invitation deep links (A20).
///
/// Distinct from ``InviteLinks`` (Click `/join`). The email and the org-invite
/// landing page use `https://myclick.camera/org-invite?invite=<uuid>`; the app
/// also accepts `myclick://org-invite?invite=<uuid>` as the custom-scheme fallback.
enum OrganisationInviteLinks {
    static let webHost = "myclick.camera"
    static let webPath = "/org-invite"
    static let schemeHost = "org-invite"
    static let inviteParam = "invite"

    struct Context: Equatable {
        let token: String
    }

    static func webURL(token: String) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = webHost
        c.path = webPath
        c.queryItems = [URLQueryItem(name: inviteParam, value: token)]
        return c.url!
    }

    static func appURL(token: String) -> URL {
        var c = URLComponents()
        c.scheme = Bundle.appURLScheme
        c.host = schemeHost
        c.queryItems = [URLQueryItem(name: inviteParam, value: token)]
        return c.url!
    }

    /// Accepts custom-scheme and https universal-link shapes. Returns nil when the
    /// URL is not an Organisation invitation link.
    static func context(from url: URL) -> Context? {
        let isScheme = url.scheme == Bundle.appURLScheme && url.host == schemeHost
        let isWeb = url.scheme == "https" && url.host == webHost && url.path == webPath
        guard isScheme || isWeb,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let token = items.first(where: { $0.name == inviteParam })?.value,
              !token.isEmpty
        else { return nil }
        return Context(token: token)
    }
}
