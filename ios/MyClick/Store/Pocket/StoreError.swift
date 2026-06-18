import Foundation

/// Errors from the encrypted pocket store. The store fails loud — no silent fallbacks.
enum StoreError: Error, Equatable {
    case codec
    case crypto
    case keychain(OSStatus)
    case journalCorrupt
    case itemNotFound(UUID)
    case blobMissing(String)
}
