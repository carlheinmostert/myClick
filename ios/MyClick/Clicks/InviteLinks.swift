import Foundation

/// Build + parse the Click invite deep-link, and compose the two-link share message.
/// Pure (no SwiftUI) so it is unit-testable.
enum InviteLinks {
    /// PLACEHOLDER — the real App Store URL is unknown until the app is published.
    /// myclick.camera is the registered domain (see brand notes).
    static let installURL = URL(string: "https://myclick.camera")!

    /// The app-link an invitee taps once installed: myclick://join?code=<token>.
    static func joinURL(token: String) -> URL {
        var c = URLComponents()
        c.scheme = "myclick"
        c.host = "join"
        c.queryItems = [URLQueryItem(name: "code", value: token)]
        return c.url!
    }

    /// Extract the invite token from an incoming URL, or nil if it isn't a join link.
    static func token(from url: URL) -> String? {
        guard url.scheme == "myclick", url.host == "join" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value
    }

    /// The message the admin shares — both links + plain context. Founder voice.
    static func shareMessage(token: String, clickName: String) -> String {
        """
        You're invited to join \(clickName) on myClick.

        Don't have the app yet? Install it: \(installURL.absoluteString)
        Already have it? Open this to join: \(joinURL(token: token).absoluteString)
        """
    }
}
