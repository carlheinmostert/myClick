# Encrypted Pocket Store — Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the headless, on-device **encrypted pocket store** — the persistent, device-bound, crypto-shreddable backing store for undecided Light Table review frames — fully test-first, with no UI.

**Architecture:** A single retention lane (`pocket`) of the on-device encrypted store specified in [ADR-0006](../../adr/0006-on-device-encrypted-store-lanes-and-persistence.md) and `myclick-protocol` `PROTOCOL.md` §8.8–§8.9. Each review frame is stored as two AES-GCM-encrypted blobs on disk (the lossless **original** and a JPEG **cached render**), each sealed under its own per-item content key. The content keys are wrapped under a single **device store key** held in the Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, non-synced — device-bound, never escrowed). A small encrypted **journal** records each item's state (`undecided` / `stamped`), its wrapped content key, its blob names, and the face metadata needed for re-review. **Crypto-shred** discards the per-item content key (and deletes the files). **Switch-off commit** is journaled and idempotent: a `stamped` item's render is written to Apple Photos, marked saved in the journal *before* the original is shredded, so an interrupted commit re-runs without double-saving or data loss. The store is a self-contained module with no dependency on the camera, the review UI, or the (not-yet-built) account identity key.

**Tech Stack:** Swift 5, CryptoKit (`AES.GCM`, `SymmetricKey`), Security (Keychain), ImageIO/CoreGraphics (`CGImageDestination`/`CGImageSource`), Foundation (`FileManager`, `Codable`), XCTest. iOS 17 target. Tests run on the iOS simulator (no Secure Enclave, no Vision — by design).

**Out of scope (belongs to the Light Table surface plan):** wiring the store into `CaptureProcessor` / `ViewfinderModel` / app launch; the review UI; the activation animation, filmstrip, frosted viewfinder, gestures; the `scratch` lane (Flow B, #105) and `stream` lane (Guardian). This plan builds only the `pocket` lane as a tested library plus its spec reconciliation.

---

## File Structure

New module under the existing `Store/` group (the `project.yml` source glob `path: MyClick` includes subdirectories automatically; tests glob `MyClickTests` likewise):

| File | Responsibility |
| --- | --- |
| `ios/MyClick/Store/Pocket/StoreError.swift` | The store's error enum (fail-loud; no silent fallbacks). |
| `ios/MyClick/Store/Pocket/ImageCodec.swift` | `CGImage` ↔ `Data` (lossless PNG for originals, JPEG for renders). |
| `ios/MyClick/Store/Pocket/StoreKey.swift` | `StoreKeyProviding` protocol + `KeychainStoreKeyProvider` (device-bound AES-256 key) + `InMemoryStoreKeyProvider` (tests). |
| `ios/MyClick/Store/Pocket/BlobCrypto.swift` | AES-GCM seal/open of `Data`; wrap/unwrap a content key under the store key. |
| `ios/MyClick/Store/Pocket/EncryptedBlobStore.swift` | Write/read/delete encrypted blob files with `FileProtectionType.complete` + excluded-from-backup. |
| `ios/MyClick/Store/Pocket/PocketJournal.swift` | `Codable` `PocketRecord` / `FaceRecord`; the encrypted journal file (load/save/mutate). |
| `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` | The facade: `putUndecided`, `stamp`, `unstamp`, `shred`, `loadAll`, `commit`, `reconcile`, `staleItems`. |
| `ios/MyClickTests/Pocket/*Tests.swift` | One test file per type above. |

Public value types crossing the module boundary (consumed later by the Light Table UI):

```swift
enum PocketState: String, Codable { case undecided, stamped }

struct PocketItem: Identifiable {       // returned by loadAll()
    let id: UUID
    let render: CGImage                  // decrypted cached render, for display
    let state: PocketState
    let createdAt: Date
    let faces: [FaceRecord]
}
```

`FaceRecord` mirrors the existing `ReviewFace` (`ios/MyClick/Review/ReviewModel.swift:17-28`) as a `Codable` struct so a persisted frame can be re-reviewed identically to the live path.

---

## Task 1: StoreError and ImageCodec

**Files:**
- Create: `ios/MyClick/Store/Pocket/StoreError.swift`
- Create: `ios/MyClick/Store/Pocket/ImageCodec.swift`
- Test: `ios/MyClickTests/Pocket/ImageCodecTests.swift`

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/ImageCodecTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class ImageCodecTests: XCTestCase {
    // A small solid-colour CGImage fixture (mirrors the hand-crafted images in FaceObscurerTests).
    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: cs,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    func test_pngRoundTrip_preservesDimensions() throws {
        let image = solid(16, 128)
        let data = try ImageCodec.encodePNG(image)
        let decoded = try ImageCodec.decode(data)
        XCTAssertEqual(decoded.width, 16)
        XCTAssertEqual(decoded.height, 16)
    }

    func test_jpegEncode_producesNonEmptyData() throws {
        let data = try ImageCodec.encodeJPEG(solid(16, 200), quality: 0.9)
        XCTAssertFalse(data.isEmpty)
    }

    func test_decode_garbage_throws() {
        XCTAssertThrowsError(try ImageCodec.decode(Data([0x00, 0x01, 0x02])))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/ImageCodecTests`
Expected: FAIL — "cannot find 'ImageCodec' in scope".

- [ ] **Step 3: Write minimal implementation**

Create `ios/MyClick/Store/Pocket/StoreError.swift`:

```swift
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
```

Create `ios/MyClick/Store/Pocket/ImageCodec.swift`:

```swift
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// CGImage <-> Data. Originals are stored lossless (PNG) so a persisted frame
/// re-detects identically to the live path; cached renders are JPEG (display only).
enum ImageCodec {
    static func encodePNG(_ image: CGImage) throws -> Data {
        try encode(image, type: UTType.png, quality: nil)
    }

    static func encodeJPEG(_ image: CGImage, quality: Double = 0.9) throws -> Data {
        try encode(image, type: UTType.jpeg, quality: quality)
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw StoreError.codec
        }
        return image
    }

    private static func encode(_ image: CGImage, type: UTType, quality: Double?) throws -> Data {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, type.identifier as CFString, 1, nil) else { throw StoreError.codec }
        var options: [CFString: Any] = [:]
        if let quality { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw StoreError.codec }
        return out as Data
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/ImageCodecTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/StoreError.swift ios/MyClick/Store/Pocket/ImageCodec.swift ios/MyClickTests/Pocket/ImageCodecTests.swift
git commit -m "feat(store): StoreError + ImageCodec for the encrypted pocket (#153)"
```

---

## Task 2: Device store key (Keychain-backed)

**Files:**
- Create: `ios/MyClick/Store/Pocket/StoreKey.swift`
- Test: `ios/MyClickTests/Pocket/StoreKeyTests.swift`

**Why Keychain-direct, not Secure-Enclave-wrapped:** the spec's required property is *device-bound, never escrowed, SE-rooted*. A `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, non-synced Keychain item satisfies all three (Keychain items in this class are protected by an SE-resident device key and never sync to iCloud Keychain) and — unlike a `SecureEnclave.P256` key — works on the simulator, so the store's crypto is testable in CI. The account identity key the spec narrates does not exist yet; Task 10 reconciles the spec wording.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/StoreKeyTests.swift`:

```swift
import XCTest
import CryptoKit
@testable import MyClick

final class StoreKeyTests: XCTestCase {
    func test_inMemoryProvider_returnsStableKey() throws {
        let provider = InMemoryStoreKeyProvider()
        let a = try provider.storeKey()
        let b = try provider.storeKey()
        XCTAssertEqual(a.rawBytes, b.rawBytes)   // same key across calls
    }

    func test_keychainProvider_persistsSameKeyAcrossInstances() throws {
        // Unique service per test run so the simulator keychain stays clean.
        let service = "test.myclick.store.\(UUID().uuidString)"
        let first = try KeychainStoreKeyProvider(service: service).storeKey()
        let second = try KeychainStoreKeyProvider(service: service).storeKey()
        XCTAssertEqual(first.rawBytes, second.rawBytes)
        try KeychainStoreKeyProvider(service: service).deleteForTesting()
    }
}

private extension SymmetricKey {
    var rawBytes: Data { withUnsafeBytes { Data($0) } }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/StoreKeyTests`
Expected: FAIL — "cannot find 'InMemoryStoreKeyProvider' in scope".

- [ ] **Step 3: Write minimal implementation**

Create `ios/MyClick/Store/Pocket/StoreKey.swift`:

```swift
import Foundation
import CryptoKit
import Security

/// Supplies the device store key that wraps every per-item content key.
protocol StoreKeyProviding {
    func storeKey() throws -> SymmetricKey
}

/// Production: a 256-bit key held in the Keychain, device-bound and never escrowed.
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` + non-synchronizable => not in iCloud
/// Keychain, not in backups, and unavailable while the device is locked.
struct KeychainStoreKeyProvider: StoreKeyProviding {
    let service: String
    let account: String

    init(service: String = "com.myclick.pocket", account: String = "device-store-key") {
        self.service = service
        self.account = account
    }

    func storeKey() throws -> SymmetricKey {
        if let existing = try load() { return existing }
        let key = SymmetricKey(size: .bits256)
        try add(key)
        return key
    }

    private func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func load() throws -> SymmetricKey? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw StoreError.keychain(status)
        }
        return SymmetricKey(data: data)
    }

    private func add(_ key: SymmetricKey) throws {
        var attrs = baseQuery()
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attrs[kSecAttrSynchronizable as String] = false
        attrs[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    /// Test-only cleanup so simulator keychain state does not leak between runs.
    func deleteForTesting() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StoreError.keychain(status)
        }
    }
}

/// Tests: a fixed in-memory key, no Keychain. Lets the crypto/persistence logic
/// be exercised purely, in the spirit of the existing protocol+fake test style.
final class InMemoryStoreKeyProvider: StoreKeyProviding {
    private let key: SymmetricKey
    init(key: SymmetricKey = SymmetricKey(size: .bits256)) { self.key = key }
    func storeKey() throws -> SymmetricKey { key }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/StoreKeyTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/StoreKey.swift ios/MyClickTests/Pocket/StoreKeyTests.swift
git commit -m "feat(store): device-bound Keychain store key (#153)"
```

---

## Task 3: BlobCrypto (AES-GCM seal/open + content-key wrap)

**Files:**
- Create: `ios/MyClick/Store/Pocket/BlobCrypto.swift`
- Test: `ios/MyClickTests/Pocket/BlobCryptoTests.swift`

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/BlobCryptoTests.swift`:

```swift
import XCTest
import CryptoKit
@testable import MyClick

final class BlobCryptoTests: XCTestCase {
    func test_sealThenOpen_roundTrips() throws {
        let key = SymmetricKey(size: .bits256)
        let plaintext = Data("a child's face".utf8)
        let sealed = try BlobCrypto.seal(plaintext, with: key)
        XCTAssertNotEqual(sealed, plaintext)                 // it is actually encrypted
        XCTAssertEqual(try BlobCrypto.open(sealed, with: key), plaintext)
    }

    func test_open_withWrongKey_throws() throws {
        let sealed = try BlobCrypto.seal(Data([1, 2, 3]), with: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try BlobCrypto.open(sealed, with: SymmetricKey(size: .bits256)))
    }

    func test_open_tamperedCiphertext_throws() throws {
        let key = SymmetricKey(size: .bits256)
        var sealed = try BlobCrypto.seal(Data([1, 2, 3, 4]), with: key)
        sealed[sealed.count - 1] ^= 0xFF                     // flip a tag byte
        XCTAssertThrowsError(try BlobCrypto.open(sealed, with: key))
    }

    func test_wrapThenUnwrap_recoversContentKey() throws {
        let storeKey = SymmetricKey(size: .bits256)
        let contentKey = SymmetricKey(size: .bits256)
        let wrapped = try BlobCrypto.wrap(contentKey, under: storeKey)
        let unwrapped = try BlobCrypto.unwrap(wrapped, under: storeKey)
        XCTAssertEqual(unwrapped.withUnsafeBytes { Data($0) },
                       contentKey.withUnsafeBytes { Data($0) })
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/BlobCryptoTests`
Expected: FAIL — "cannot find 'BlobCrypto' in scope".

- [ ] **Step 3: Write minimal implementation**

Create `ios/MyClick/Store/Pocket/BlobCrypto.swift`:

```swift
import Foundation
import CryptoKit

/// AES-GCM sealing for blobs, and key-wrapping for per-item content keys.
/// GCM gives confidentiality + integrity: a wrong key or a tampered byte fails to open.
enum BlobCrypto {
    static func seal(_ plaintext: Data, with key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else { throw StoreError.crypto }
        return combined
    }

    static func open(_ ciphertext: Data, with key: SymmetricKey) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw StoreError.crypto
        }
    }

    /// Wrap a content key by sealing its raw bytes under the store key.
    static func wrap(_ contentKey: SymmetricKey, under storeKey: SymmetricKey) throws -> Data {
        try seal(contentKey.withUnsafeBytes { Data($0) }, with: storeKey)
    }

    static func unwrap(_ wrapped: Data, under storeKey: SymmetricKey) throws -> SymmetricKey {
        SymmetricKey(data: try open(wrapped, with: storeKey))
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/BlobCryptoTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/BlobCrypto.swift ios/MyClickTests/Pocket/BlobCryptoTests.swift
git commit -m "feat(store): AES-GCM blob crypto + content-key wrapping (#153)"
```

---

## Task 4: EncryptedBlobStore (on-disk files)

**Files:**
- Create: `ios/MyClick/Store/Pocket/EncryptedBlobStore.swift`
- Test: `ios/MyClickTests/Pocket/EncryptedBlobStoreTests.swift`

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/EncryptedBlobStoreTests.swift`:

```swift
import XCTest
@testable import MyClick

final class EncryptedBlobStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-test-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func test_writeThenRead_roundTrips() throws {
        let store = try EncryptedBlobStore(directory: dir)
        let bytes = Data([10, 20, 30, 40])
        try store.write(bytes, name: "a.blob")
        XCTAssertEqual(try store.read(name: "a.blob"), bytes)
    }

    func test_delete_removesFile() throws {
        let store = try EncryptedBlobStore(directory: dir)
        try store.write(Data([1]), name: "b.blob")
        XCTAssertTrue(store.exists(name: "b.blob"))
        try store.delete(name: "b.blob")
        XCTAssertFalse(store.exists(name: "b.blob"))
    }

    func test_read_missing_throws() throws {
        let store = try EncryptedBlobStore(directory: dir)
        XCTAssertThrowsError(try store.read(name: "nope.blob"))
    }

    func test_writtenFile_isExcludedFromBackup() throws {
        let store = try EncryptedBlobStore(directory: dir)
        try store.write(Data([1, 2]), name: "c.blob")
        let url = dir.appendingPathComponent("c.blob")
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/EncryptedBlobStoreTests`
Expected: FAIL — "cannot find 'EncryptedBlobStore' in scope".

- [ ] **Step 3: Write minimal implementation**

Create `ios/MyClick/Store/Pocket/EncryptedBlobStore.swift`:

```swift
import Foundation

/// Reads/writes opaque (already-encrypted) blobs as files in a directory inside the
/// app container. Applies complete file protection and excludes from backup, per
/// PROTOCOL.md §8.8. It does not encrypt — callers pass ciphertext.
struct EncryptedBlobStore {
    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
    }

    func write(_ ciphertext: Data, name: String) throws {
        var url = directory.appendingPathComponent(name)
        try ciphertext.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    func read(name: String) throws -> Data {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreError.blobMissing(name)
        }
        return try Data(contentsOf: url)
    }

    func delete(name: String) throws {
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func exists(name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/EncryptedBlobStoreTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/EncryptedBlobStore.swift ios/MyClickTests/Pocket/EncryptedBlobStoreTests.swift
git commit -m "feat(store): on-disk encrypted blob store with file protection (#153)"
```

---

## Task 5: PocketJournal (encrypted record store)

**Files:**
- Create: `ios/MyClick/Store/Pocket/PocketJournal.swift`
- Test: `ios/MyClickTests/Pocket/PocketJournalTests.swift`

The journal is a single AES-GCM-encrypted file (`journal.enc`) holding `[PocketRecord]`. Each record carries the item's wrapped content key, so crypto-shred = remove the record (the content key vanishes; the blobs become unrecoverable).

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/PocketJournalTests.swift`:

```swift
import XCTest
import CryptoKit
@testable import MyClick

final class PocketJournalTests: XCTestCase {
    private var dir: URL!
    private let storeKey = SymmetricKey(size: .bits256)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("journal-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func record(_ id: UUID) -> PocketRecord {
        PocketRecord(id: id, state: .undecided, createdAt: Date(timeIntervalSince1970: 100),
                     decidedAt: nil, savedToPhotos: false,
                     wrappedContentKey: Data([9, 9, 9]),
                     originalBlob: "\(id).orig", renderBlob: "\(id).render", faces: [])
    }

    func test_emptyJournal_loadsEmpty() throws {
        let journal = PocketJournal(url: dir.appendingPathComponent("journal.enc"), storeKey: storeKey)
        XCTAssertEqual(try journal.load().count, 0)
    }

    func test_upsertThenReload_persistsRecord() throws {
        let url = dir.appendingPathComponent("journal.enc")
        let id = UUID()
        try PocketJournal(url: url, storeKey: storeKey).upsert(record(id))
        let reloaded = try PocketJournal(url: url, storeKey: storeKey).load()
        XCTAssertEqual(reloaded.map(\.id), [id])
    }

    func test_journalFile_isEncrypted() throws {
        let url = dir.appendingPathComponent("journal.enc")
        try PocketJournal(url: url, storeKey: storeKey).upsert(record(UUID()))
        let raw = try Data(contentsOf: url)
        XCTAssertNil(String(data: raw, encoding: .utf8)?.range(of: ".orig"))   // not plaintext
    }

    func test_remove_dropsRecord() throws {
        let url = dir.appendingPathComponent("journal.enc")
        let id = UUID()
        let journal = PocketJournal(url: url, storeKey: storeKey)
        try journal.upsert(record(id))
        try journal.remove(id)
        XCTAssertEqual(try PocketJournal(url: url, storeKey: storeKey).load().count, 0)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketJournalTests`
Expected: FAIL — "cannot find 'PocketRecord' in scope".

- [ ] **Step 3: Write minimal implementation**

Create `ios/MyClick/Store/Pocket/PocketJournal.swift`:

```swift
import Foundation
import CryptoKit
import CoreGraphics

/// A persisted face decision, mirroring ReviewFace so a stored frame re-reviews
/// identically to the live path. CGRect is Codable via Foundation.
struct FaceRecord: Codable, Equatable {
    var rect: CGRect
    var isMatch: Bool
    var isHidden: Bool
    var source: String      // "detected" | "manual"
    var shape: String       // "rect" | ...
}

/// One pocket item's metadata. Holds the wrapped content key — removing the record
/// is the crypto-shred (the key is gone, the blobs become unrecoverable).
struct PocketRecord: Codable, Equatable, Identifiable {
    let id: UUID
    var state: PocketState
    let createdAt: Date
    var decidedAt: Date?
    var savedToPhotos: Bool
    let wrappedContentKey: Data
    let originalBlob: String
    let renderBlob: String
    var faces: [FaceRecord]
}

enum PocketState: String, Codable { case undecided, stamped }

/// The encrypted journal file. Whole-file AES-GCM under the store key; rewritten on
/// every mutation (the pocket is small — tens of items, not thousands).
struct PocketJournal {
    let url: URL
    let storeKey: SymmetricKey

    func load() throws -> [PocketRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let ciphertext = try Data(contentsOf: url)
        let plaintext = try BlobCrypto.open(ciphertext, with: storeKey)
        do { return try JSONDecoder().decode([PocketRecord].self, from: plaintext) }
        catch { throw StoreError.journalCorrupt }
    }

    func save(_ records: [PocketRecord]) throws {
        let plaintext = try JSONEncoder().encode(records)
        let ciphertext = try BlobCrypto.seal(plaintext, with: storeKey)
        try ciphertext.write(to: url, options: [.atomic, .completeFileProtection])
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try u.setResourceValues(values)
    }

    func upsert(_ record: PocketRecord) throws {
        var records = try load()
        if let i = records.firstIndex(where: { $0.id == record.id }) { records[i] = record }
        else { records.append(record) }
        try save(records)
    }

    func remove(_ id: UUID) throws {
        try save(try load().filter { $0.id != id })
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketJournalTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/PocketJournal.swift ios/MyClickTests/Pocket/PocketJournalTests.swift
git commit -m "feat(store): encrypted pocket journal with face metadata (#153)"
```

---

## Task 6: EncryptedPocketStore facade — put / load / stamp / shred

**Files:**
- Create: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Test: `ios/MyClickTests/Pocket/EncryptedPocketStoreTests.swift`

The facade composes the key provider, blob store, and journal. This task covers `putUndecided`, `loadAll`, `stamp`/`unstamp`, and `shred`. Task 7 adds `commit`; Task 8 adds `reconcile`; Task 9 adds `staleItems`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/EncryptedPocketStoreTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class EncryptedPocketStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-store-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: cs,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    func test_putUndecided_thenLoadAll_returnsRenderAndState() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(16, 50), render: solid(16, 200), faces: [])
        let items = try store.loadAll()
        XCTAssertEqual(items.map(\.id), [id])
        XCTAssertEqual(items.first?.state, .undecided)
        XCTAssertEqual(items.first?.render.width, 16)
    }

    func test_undecided_survivesAcrossStoreInstances() throws {
        // Share ONE key provider so the second instance can decrypt the first's journal
        // (the InMemory provider mints a fresh key per instance, so reuse the instance).
        let key = InMemoryStoreKeyProvider()
        let a = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try a.putUndecided(original: solid(8, 10), render: solid(8, 20), faces: [])
        let b = try EncryptedPocketStore(directory: dir, keyProvider: key)
        XCTAssertEqual(try b.loadAll().map(\.id), [id])   // persisted across instances
    }

    func test_stamp_thenLoadAll_showsStamped_andUnstampReverts() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        try store.stamp(id)
        XCTAssertEqual(try store.loadAll().first?.state, .stamped)
        try store.unstamp(id)
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
    }

    func test_shred_removesItem_andOriginalIsUnrecoverable() throws {
        let store = try makeStore()
        let id = try store.putUndecided(original: solid(8, 1), render: solid(8, 2), faces: [])
        try store.shred(id)
        XCTAssertEqual(try store.loadAll().count, 0)
        XCTAssertThrowsError(try store.decryptOriginalForTesting(id))   // key gone
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/EncryptedPocketStoreTests`
Expected: FAIL — "cannot find 'EncryptedPocketStore' in scope".

- [ ] **Step 3: Write minimal implementation**

Create `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`:

```swift
import Foundation
import CryptoKit
import CoreGraphics

/// The encrypted pocket — the persistent backing store for undecided Light Table
/// frames. Headless: no camera, no UI. Per ADR-0006 / PROTOCOL.md §8.8-8.9.
final class EncryptedPocketStore {
    private let blobs: EncryptedBlobStore
    private let journal: PocketJournal
    private let storeKey: SymmetricKey

    init(directory: URL, keyProvider: StoreKeyProviding) throws {
        self.storeKey = try keyProvider.storeKey()
        self.blobs = try EncryptedBlobStore(directory: directory)
        self.journal = PocketJournal(
            url: directory.appendingPathComponent("journal.enc"), storeKey: storeKey)
    }

    /// Persist a captured frame as an undecided pocket item. Returns its id.
    @discardableResult
    func putUndecided(original: CGImage, render: CGImage, faces: [FaceRecord]) throws -> UUID {
        let id = UUID()
        let contentKey = SymmetricKey(size: .bits256)
        let originalName = "\(id).orig.enc"
        let renderName = "\(id).render.enc"
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodePNG(original), with: contentKey),
                        name: originalName)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: contentKey),
                        name: renderName)
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: Date(), decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: try BlobCrypto.wrap(contentKey, under: storeKey),
            originalBlob: originalName, renderBlob: renderName, faces: faces)
        try journal.upsert(record)
        return id
    }

    /// Every item, decrypting only the (cheap) render for display.
    func loadAll() throws -> [PocketItem] {
        try journal.load().map { record in
            let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
            let render = try ImageCodec.decode(
                try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
            return PocketItem(id: record.id, render: render, state: record.state,
                              createdAt: record.createdAt, faces: record.faces)
        }
    }

    func stamp(_ id: UUID) throws { try setState(id, .stamped, decidedAt: Date()) }
    func unstamp(_ id: UUID) throws { try setState(id, .undecided, decidedAt: nil) }

    /// Crypto-shred: drop the journal record (its wrapped content key with it),
    /// then delete the now-unrecoverable blob files.
    func shred(_ id: UUID) throws {
        guard let record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        try journal.remove(id)
        try blobs.delete(name: record.originalBlob)
        try blobs.delete(name: record.renderBlob)
    }

    private func setState(_ id: UUID, _ state: PocketState, decidedAt: Date?) throws {
        guard var record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        record.state = state
        record.decidedAt = decidedAt
        try journal.upsert(record)
    }

    /// Test-only: prove that after shred the original cannot be decrypted.
    func decryptOriginalForTesting(_ id: UUID) throws -> CGImage {
        guard let record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.originalBlob), with: key))
    }
}

/// A pocket item as the UI consumes it: the decrypted render for display, plus the
/// metadata needed to re-review. The original is decrypted on demand, never eagerly.
struct PocketItem: Identifiable {
    let id: UUID
    let render: CGImage
    let state: PocketState
    let createdAt: Date
    let faces: [FaceRecord]
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/EncryptedPocketStoreTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/EncryptedPocketStoreTests.swift
git commit -m "feat(store): EncryptedPocketStore put/load/stamp/shred (#153)"
```

---

## Task 7: Switch-off commit (journaled, idempotent)

**Files:**
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Test: `ios/MyClickTests/Pocket/PocketCommitTests.swift`

Switch-off walks the pocket: each `stamped` item's render is written to Apple Photos and marked `savedToPhotos` in the journal **before** the original is shredded; `undecided` items stay. Re-running after an interruption must not write a photo twice. We inject a `PhotoSaving` (the existing protocol at `ios/MyClick/Review/PhotoLibrarySaver.swift:7`) so a fake can simulate a crash.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/PocketCommitTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

private final class SpySaver: PhotoSaving {
    var saved: [CGImage] = []
    var failAfter: Int? = nil      // throw once this many saves have succeeded
    struct Boom: Error {}
    func save(_ image: CGImage) async throws {
        if let n = failAfter, saved.count >= n { throw Boom() }
        saved.append(image)
    }
}

final class PocketCommitTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("commit-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ g: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(g) / 255, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    func test_commit_savesStamped_keepsUndecided() async throws {
        let s = try store()
        let stamped = try s.putUndecided(original: solid(1), render: solid(2), faces: [])
        _ = try s.putUndecided(original: solid(3), render: solid(4), faces: [])   // undecided
        try s.stamp(stamped)
        let saver = SpySaver()

        try await s.commit(using: saver)

        XCTAssertEqual(saver.saved.count, 1)                 // only the stamped one
        let remaining = try s.loadAll()
        XCTAssertEqual(remaining.count, 1)                   // the undecided one stays
        XCTAssertEqual(remaining.first?.state, .undecided)
    }

    func test_commit_isIdempotent_afterInterruption() async throws {
        let s = try store()
        let a = try s.putUndecided(original: solid(1), render: solid(2), faces: [])
        let b = try s.putUndecided(original: solid(3), render: solid(4), faces: [])
        try s.stamp(a); try s.stamp(b)

        let crashy = SpySaver(); crashy.failAfter = 1
        await XCTAssertThrowsErrorAsync(try await s.commit(using: crashy))   // dies after 1 save

        // Re-run with a clean saver: the already-saved item must NOT be saved again.
        let resume = SpySaver()
        try await s.commit(using: resume)
        XCTAssertEqual(resume.saved.count, 1)                // only the not-yet-saved one
        XCTAssertEqual(try s.loadAll().count, 0)             // both committed + shredded
    }
}

// Small async-throws assertion helper.
func XCTAssertThrowsErrorAsync(_ expression: @autoclosure () async throws -> Void,
                               file: StaticString = #filePath, line: UInt = #line) async {
    do { try await expression(); XCTFail("Expected error", file: file, line: line) }
    catch { /* expected */ }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketCommitTests`
Expected: FAIL — "value of type 'EncryptedPocketStore' has no member 'commit'".

- [ ] **Step 3: Write minimal implementation**

Add to `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (inside the class):

```swift
    /// Switch off the Light Table: write each stamped item's render to Photos and
    /// crypto-shred its original; leave undecided items in place. Journaled and
    /// idempotent — `savedToPhotos` is persisted before the shred, so a re-run after
    /// an interruption neither saves twice nor loses a frame.
    func commit(using saver: PhotoSaving) async throws {
        for record in try journal.load() where record.state == .stamped {
            if !record.savedToPhotos {
                let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                let render = try ImageCodec.decode(
                    try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                try await saver.save(render)
                var updated = record
                updated.savedToPhotos = true
                try journal.upsert(updated)     // persist "saved" BEFORE shredding
            }
            try shred(record.id)
        }
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketCommitTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/PocketCommitTests.swift
git commit -m "feat(store): journaled, idempotent switch-off commit (#153)"
```

---

## Task 8: Launch reconciliation

**Files:**
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Test: `ios/MyClickTests/Pocket/PocketReconcileTests.swift`

On launch the pocket lane is verified, not emptied (that is the scratch lane's policy — PROTOCOL.md §8.8). Reconcile: drop journal records whose blob files are missing, and delete orphaned blob files with no journal record.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/PocketReconcileTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class PocketReconcileTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("recon-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid() -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8)); return ctx.makeImage()!
    }

    func test_reconcile_dropsRecordWithMissingBlob() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try s.putUndecided(original: solid(), render: solid(), faces: [])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).render.enc"))
        try s.reconcile()
        XCTAssertEqual(try s.loadAll().count, 0)
    }

    func test_reconcile_deletesOrphanBlob() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let orphan = dir.appendingPathComponent("\(UUID()).orig.enc")
        try Data([1, 2, 3]).write(to: orphan)
        try s.reconcile()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func test_reconcile_keepsHealthyItem() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        _ = try s.putUndecided(original: solid(), render: solid(), faces: [])
        try s.reconcile()
        XCTAssertEqual(try s.loadAll().count, 1)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketReconcileTests`
Expected: FAIL — "value of type 'EncryptedPocketStore' has no member 'reconcile'".

- [ ] **Step 3: Write minimal implementation**

Add to `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (inside the class). The directory is needed for orphan scanning, so capture it in `init`.

First, add a stored property and capture it in `init` (modify the existing init):

```swift
    private let directory: URL
```
and at the top of `init(directory:keyProvider:)` add:
```swift
        self.directory = directory
```

Then add the method:

```swift
    /// Verify the pocket on launch: prune records whose blobs vanished, and delete
    /// orphan blob files with no record. The pocket persists — it is not emptied.
    func reconcile() throws {
        let records = try journal.load()
        var kept: [PocketRecord] = []
        for record in records {
            if blobs.exists(name: record.originalBlob) && blobs.exists(name: record.renderBlob) {
                kept.append(record)
            } else {
                try blobs.delete(name: record.originalBlob)
                try blobs.delete(name: record.renderBlob)
            }
        }
        if kept.count != records.count { try journal.save(kept) }

        let referenced = Set(kept.flatMap { [$0.originalBlob, $0.renderBlob] })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".enc") && name != "journal.enc"
            && !referenced.contains(name) {
            try blobs.delete(name: name)
        }
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketReconcileTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/PocketReconcileTests.swift
git commit -m "feat(store): launch reconciliation for the pocket lane (#153)"
```

---

## Task 9: Stale-item query (bounded-with-a-nudge)

**Files:**
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Test: `ios/MyClickTests/Pocket/PocketStaleTests.swift`

The retention nudge is surfaced by the UI (later plan); the store only answers "which undecided items are older than X / are there more than N?" It never deletes — it reports.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/PocketStaleTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class PocketStaleTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("stale-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid() -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8)); return ctx.makeImage()!
    }

    func test_staleItems_returnsOnlyOlderThanCutoff() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        _ = try s.putUndecided(original: solid(), render: solid(), faces: [])  // created "now"
        // Nothing is 30 days old yet.
        XCTAssertEqual(try s.staleItems(olderThan: 30 * 24 * 3600).count, 0)
        // Everything is older than 0 seconds.
        XCTAssertEqual(try s.staleItems(olderThan: 0).count, 1)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketStaleTests`
Expected: FAIL — "value of type 'EncryptedPocketStore' has no member 'staleItems'".

- [ ] **Step 3: Write minimal implementation**

Add to `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (inside the class):

```swift
    /// Undecided items older than `age` seconds. The bounded-with-a-nudge prompt is
    /// the UI's to raise; the store never deletes on its own.
    func staleItems(olderThan age: TimeInterval, now: Date = Date()) throws -> [PocketItem] {
        let cutoff = now.addingTimeInterval(-age)
        let staleIDs = Set(try journal.load()
            .filter { $0.state == .undecided && $0.createdAt < cutoff }
            .map(\.id))
        return try loadAll().filter { staleIDs.contains($0.id) }
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/PocketStaleTests`
Expected: PASS (1 test).

- [ ] **Step 5: Run the whole pocket suite + commit**

Run: `xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 15 Pro' -only-testing:MyClickTests/ImageCodecTests -only-testing:MyClickTests/StoreKeyTests -only-testing:MyClickTests/BlobCryptoTests -only-testing:MyClickTests/EncryptedBlobStoreTests -only-testing:MyClickTests/PocketJournalTests -only-testing:MyClickTests/EncryptedPocketStoreTests -only-testing:MyClickTests/PocketCommitTests -only-testing:MyClickTests/PocketReconcileTests -only-testing:MyClickTests/PocketStaleTests`
Expected: PASS (all pocket tests green).

```bash
git add ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/PocketStaleTests.swift
git commit -m "feat(store): stale-item query for the retention nudge (#153)"
```

---

## Task 10: Reconcile the spec to the built key management (docs → main)

**Files:**
- Modify: `myclick-protocol` `PROTOCOL.md` §8.8 (a sibling repo at `/Users/chm/dev/myclick-protocol`)
- Modify: `docs/adr/0006-on-device-encrypted-store-lanes-and-persistence.md`

The spec narrates the device store key as "wrapped under the account identity key (Secure Enclave)." That subsystem is not built; the store key is instead held directly in the SE-protected Keychain (`ThisDeviceOnly`, non-synced) — the same device-bound, never-escrowed, SE-rooted property, and testable on the simulator. Update the normative text so spec and code agree (protocol-spec-first; no silent deviation). This is a **docs** change — it goes direct to `main` via a worktree, per the house rules, not onto the code branch.

- [ ] **Step 1: Update PROTOCOL.md §8.8 "Keys" paragraph**

In `/Users/chm/dev/myclick-protocol/PROTOCOL.md`, in the §8.8 **Keys** paragraph, change the description of where the store key lives so it reads (key clause): the device store key is "**held in the Keychain as device-only and non-synced** (Keychain items in this protection class are protected by a Secure-Enclave-resident device key and never sync to iCloud Keychain or appear in backups); wrapping it under the account identity key is an equivalent option once that subsystem exists." Keep the rest (never escrowed, fresh per device, empty store on a new phone) unchanged.

Also update the §3.1 table row for the **Device store key** "Wrapped / protected by" cell from "Wrapped by the account identity key (Secure Enclave)" to "Held in the Secure-Enclave-protected Keychain (device-only, non-synced); optionally wrapped under the account identity key once built".

- [ ] **Step 2: Update ADR-0006**

In `docs/adr/0006-on-device-encrypted-store-lanes-and-persistence.md`, in §2 **Keys (device-bound by design)**, change "wrapped under the account identity key (Secure Enclave, non-exportable), and held in the Keychain as device-only / non-synced" to note the implemented form: "held in the Keychain as device-only / non-synced — protected by a Secure-Enclave-resident device key — and, once the account identity key subsystem exists, optionally wrapped under it. Either form is device-bound, SE-rooted, and never escrowed." Add a one-line note under §4 Consequences: "The account identity key (PROTOCOL §3) is not yet implemented; the store ships with the Keychain-direct form, which is the testable-in-CI equivalent."

- [ ] **Step 3: Commit both docs direct to main**

For the protocol repo (sibling), via a worktree off `origin/main`:

```bash
cd /Users/chm/dev/myclick-protocol
git worktree add -b spec/pocket-keychain ../mcp-wt origin/main
cd ../mcp-wt && git reset --hard origin/main
# (apply the §8.8 + §3.1 edits)
git commit -am "docs(protocol): device store key held in SE-protected Keychain (device-only) (#153)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
git push origin HEAD:main
cd /Users/chm/dev/myclick-protocol && git worktree remove ../mcp-wt && git branch -D spec/pocket-keychain
```

For the ADR (myClick `main`), commit from the docs worktree the executing session is using:

```bash
git add docs/adr/0006-on-device-encrypted-store-lanes-and-persistence.md
git commit -m "docs(adr): ADR-0006 store key uses SE-protected Keychain (device-only) (#153)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
git push origin HEAD:main
```

No code or test change in this task — verification is "the spec now matches the build."

---

## Definition of done

- All nine pocket test files pass on the iOS simulator (run the combined command in Task 9 Step 5).
- `xcodegen generate` was run before the first device/simulator build (the `.xcodeproj` is generated and gitignored — new files under `ios/MyClick/Store/Pocket/` and `ios/MyClickTests/Pocket/` must be regenerated into the project).
- The store has no dependency on the camera, the review UI, or the account identity key.
- The spec (PROTOCOL §8.8 + ADR-0006) matches the built key management.
- Code lands on `staging` (feature branch → staging); the two docs land on `main`.

## Notes for the executing engineer

- **Run `xcodegen generate` from `ios/` before the first build.** The project is XcodeGen-generated and gitignored; new source files are otherwise invisible to the build (a known gotcha that produces "cannot find type in scope").
- **CI recipe** (matches `.github/workflows/ios-ci.yml`): Xcode 16.2, `xcodegen generate`, simulator `iPhone 15 Pro` / iOS 17.5. These pocket tests are pure logic + Keychain/Files — none need Vision/CoreML or device hardware, so unlike the quarantined Vision tests they run in CI.
- **No silent fallbacks.** Every failure path throws `StoreError`; callers (the later UI) surface it. Do not add `try?`-and-continue anywhere on the load-bearing read/decrypt/commit paths.
- **The original is lossless (PNG), the render is JPEG.** This keeps re-detection/face-fix faithful to the live path while keeping the display blob cheap.
- **Branch:** ask Carl for the branch name; suggested `feat/encrypted-pocket-store`. Target `staging`.
