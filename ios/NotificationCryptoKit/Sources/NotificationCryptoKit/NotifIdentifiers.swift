import Foundation

/// The shared identifiers that bind the app and the Notification Service Extension to the SAME
/// App Group container and keychain access group (ADR-0030, PROTOCOL.md §12). These are the only
/// configuration the bridge needs; both targets carry the matching entitlements in `project.yml`.
public enum NotifIdentifiers {
    /// The App Group both processes share. The wrapped-group-key cache (`NotifCache`) lives in this
    /// container; the NSE reads what the app wrote. Must match the `application-groups` entitlement
    /// on BOTH targets.
    public static let appGroup = "group.camera.myclick.ios"

    /// The keychain access group the notification keypair lives in. A SHARED group (not the
    /// Enclave-bound identity key's fixed group) is the crux of the bridge: a fresh P-256 keypair
    /// minted into this group is reachable from both the app (to wrap) and the NSE (to unwrap). Must
    /// match the `keychain-access-groups` entitlement on BOTH targets. The leading `$(AppIdentifierPrefix)`
    /// / team-id prefix is supplied by the OS at access time when the access-group string is unprefixed.
    public static let keychainAccessGroup = "camera.myclick.shared"

    /// The keychain service + account under which the notification keypair's private-key material is
    /// stored (a generic-password item, the same storage shape the identity key uses).
    public static let notificationKeyService = "camera.myclick.notification-key"
    public static let notificationKeyAccount = "notification-key.v1"

    /// The file name of the wrapped-group-key cache inside the App Group container.
    public static let cacheFileName = "notif-key-cache.json"
}
