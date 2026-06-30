// swift-tools-version: 5.9
import PackageDescription

// NotificationCryptoKit — the extension-safe crypto bridge for Live Notifications Flavor A.
//
// A minimal, self-contained local package linked by BOTH the app and the Notification Service
// Extension (NSE). It carries ONLY what a cold push needs to assemble an obscured thumbnail in a
// separate process:
//   * KeyWrap   — ECIES unwrap under a P-256 private key (the notification keypair's private half).
//   * BlobCrypto — AES-256-GCM open + per-item key unwrap (the streaming byte-plane open).
//   * NotifCache — Codable read/write over the shared App Group container (file-protected).
//   * NotificationKey — the P-256 keypair accessor, read from the shared keychain access group.
//
// It deliberately depends on NOTHING but Foundation + CryptoKit. It MUST NOT pull in CryptoCore,
// the Vault/Identity key stores, the Supabase client, or RecognitionKit — the NSE never touches the
// Secure-Enclave identity key (an Enclave key's access group is fixed at creation and can't move to
// a shared group; that is the whole reason for the cached-group-key bridge, ADR-0030 / PROTOCOL §12).
// The KeyWrap/BlobCrypto logic here is a faithful copy of `ios/MyClick/Crypto/KeyWrap.swift` +
// `ios/MyClick/Store/Pocket/BlobCrypto.swift` so app and extension share BYTE-IDENTICAL crypto.
let package = Package(
    name: "NotificationCryptoKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "NotificationCryptoKit", targets: ["NotificationCryptoKit"])
    ],
    targets: [
        .target(name: "NotificationCryptoKit"),
        .testTarget(
            name: "NotificationCryptoKitTests",
            dependencies: ["NotificationCryptoKit"]
        )
    ]
)
