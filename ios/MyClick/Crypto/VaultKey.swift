import Foundation
import CryptoKit

/// The account vault key (PROTOCOL.md §3.1, §2 "Vault key").
///
/// An AES-256 symmetric key, one per account, that wraps the owner's own content keys
/// (holder + dependents) for the owner's private access at rest. It is the portable secret
/// recovered on a new device — escrowed in iCloud Keychain (§10). A thin value type so the
/// raw key never leaks into general code; everything that needs it goes through
/// `VaultCryptoService`.
struct VaultKey: Equatable {
    let symmetricKey: SymmetricKey

    init(_ key: SymmetricKey) { self.symmetricKey = key }

    /// Mint a fresh AES-256 vault key.
    static func generate() -> VaultKey { VaultKey(SymmetricKey(size: .bits256)) }

    static func == (lhs: VaultKey, rhs: VaultKey) -> Bool {
        lhs.symmetricKey.rawBytes == rhs.symmetricKey.rawBytes
    }
}
