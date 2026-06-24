import XCTest
@testable import MyClick

/// The magic-link callback URL must be built from the app's OWN registered URL scheme, not a
/// hardcoded `myclick`. That is what isolates the .dev flavour: the production build's callback is
/// `myclick://login-callback`, the .dev build's is `myclickdev://login-callback`, so a magic link
/// always comes back to the flavour that requested it instead of opening the wrong app.
final class AuthServiceCallbackTests: XCTestCase {
    func test_callbackURL_usesRegisteredScheme() {
        XCTAssertEqual(AuthService.callbackURL.scheme, Bundle.appURLScheme)
        XCTAssertEqual(AuthService.callbackURL.absoluteString, "\(Bundle.appURLScheme)://login-callback")
    }

    /// The callback host/path is the fixed `login-callback` seam `MyClickApp.onOpenURL` exchanges,
    /// regardless of flavour — only the scheme varies.
    func test_callbackURL_pointsAtLoginCallback() {
        XCTAssertEqual(AuthService.callbackURL.host, "login-callback")
    }
}
