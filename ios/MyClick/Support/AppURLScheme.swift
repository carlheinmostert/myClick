import Foundation

extension Bundle {
    /// The app's own registered custom URL scheme — `myclick` for the production
    /// build, `myclickdev` for the Debug/.dev build.
    ///
    /// Read from the running bundle's `CFBundleURLTypes` (the first entry's first
    /// scheme) rather than hardcoded, so deep-links the app *builds* (the Click-invite
    /// link and the Supabase magic-link callback) always match the scheme the app is
    /// actually *registered to catch*. The two flavours carry different schemes
    /// (project.yml's per-config `URL_SCHEME`), so a hardcoded `myclick` would make the
    /// .dev build mint links that open the production app — exactly the flavour
    /// collision we set out to fix.
    ///
    /// Falls back to `myclick` if no scheme is registered (an unreachable mis-build, but
    /// kept total so callers never crash). This is read-only Info.plist metadata, so it
    /// is cheap and side-effect-free.
    static var appURLScheme: String {
        guard
            let urlTypes = main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
            let schemes = urlTypes.first?["CFBundleURLSchemes"] as? [String],
            let scheme = schemes.first,
            !scheme.isEmpty
        else {
            return "myclick"
        }
        return scheme
    }
}
