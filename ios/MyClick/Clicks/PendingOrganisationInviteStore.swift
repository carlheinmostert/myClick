import Foundation
import Security

/// Durable home for an Organisation invitation token captured while signed out (A20).
/// Same Keychain posture as ``PendingInviteStore``: the token is a capability.
enum PendingOrganisationInviteStore {
    struct Pending: Equatable, Codable {
        let token: String
        let capturedAt: Date
    }

    static let lifetime: TimeInterval = 14 * 24 * 60 * 60
    private static let service = "camera.myclick.ios.pending-organisation-invite"
    private static let account = "pending"

    static func store(token: String) {
        let pending = Pending(token: token, capturedAt: Date())
        guard let data = try? JSONEncoder().encode(pending) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load() -> Pending? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data,
              let pending = try? JSONDecoder().decode(Pending.self, from: data)
        else { return nil }
        if Date().timeIntervalSince(pending.capturedAt) > lifetime {
            clear()
            return nil
        }
        return pending
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
