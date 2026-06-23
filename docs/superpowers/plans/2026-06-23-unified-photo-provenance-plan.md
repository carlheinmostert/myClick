# Unified Photo Provenance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to execute this plan. Each task is a self-contained red-green-refactor unit; dispatch one task per sub-agent, verify the test command output before moving on, and commit at each task boundary. Do not batch tasks.

**Goal:** Add an identity-free provenance stamp to the metadata of every photo myClick develops to Apple Photos — captured (Mode A) or imported (Mode B) — written redundantly to EXIF `UserComment` and a custom XMP namespace, baked into the JPEG bytes with ImageIO *before* the bytes reach `PHAssetCreationRequest`. Add an on-demand, dev-only report that reads those stamps back. No new server data-flow; the photos are the record.

**Architecture:** A pure value type (`ProvenanceStamp`) with a pure codec (token string ⇄ stamp) is the testable core. A pure ImageIO pair (`ProvenanceWriter`/`ProvenanceReader`) embeds and re-reads the token in two containers. Two new optional+defaulted fields on `PocketRecord` (`mode`, `clickRefs`) thread the per-photo context through the encrypted pocket; counts are *recomputed at develop* from the final face set (never persisted). The widened `PhotoSaving.save(_:stamp:)` is the single seam where the stamp meets the bytes; both develop paths (`EncryptedPocketStore.commit` healthy; `ReviewQueue.save` degraded fallback) build a stamp and call it. The report (`ProvenanceReportView`) reuses the existing pickers via a new Data-returning variant, reads stamps with `ProvenanceReader`, and resolves Click ids → names locally so the file stamp stays name-free.

**Tech Stack:** Swift 5.9 / SwiftUI, iOS 17+, ImageIO (`CGImageSource`, `CGImageDestination`, `CGImageMetadata`), Photos. Tests are XCTest in target `MyClickTests` (scheme `MyClick`, default test plan `MyClick.xctestplan`), run on the `iPhone 17 Pro` simulator. JPEG output only (avoids the iOS-simulator HEIC-finalize quirk, so the writer/reader round-trip is sim-verifiable). New `.swift` files under `ios/MyClick/...` and `ios/MyClickTests/...` auto-include on `xcodegen generate`. Work on `staging`; commits use no-emoji messages.

---

## File Structure

New and modified files, one responsibility each.

**New — app (`ios/MyClick/Provenance/`):**
- `ProvenanceStamp.swift` — the value type (`mode`, `clickIDs`, `kept`, `obscured`, `timestamp`, `appVersion`, schema `v`) + a pure codec (`encode() -> String`, `init?(token:)`), schema-version-first, malformed → nil. No I/O.
- `ProvenanceWriter.swift` — pure ImageIO: given source JPEG `Data` (or `CGImage` + source properties) and a `ProvenanceStamp`, returns JPEG `Data` with the token in EXIF `UserComment` *and* the myClick XMP namespace, preserving source properties (orientation included).
- `ProvenanceReader.swift` — pure ImageIO: given image `Data`, returns `ProvenanceStamp?` (XMP first, then EXIF; nil when absent — never an error).
- `ProvenanceNamespace.swift` — the single source of truth for the XMP namespace URI/prefix and the EXIF/XMP key constants both writer and reader use.

**New — app (`ios/MyClick/Settings/`):**
- `ProvenanceReportView.swift` — the dev-only report surface (per-photo + batch aggregate), reusing the Data-returning pickers and resolving Click ids → names locally.

**New — tests (`ios/MyClickTests/Provenance/`):**
- `ProvenanceStampTests.swift` — codec round-trip, schema-version tolerance, malformed → nil.
- `ProvenanceWriterReaderTests.swift` — write→read round-trip on real JPEG bytes (EXIF and XMP independently), unstamped → nil, orientation preserved.
- `ProvenanceStampAssemblyTests.swift` — `ProvenanceStamp.from(record:appVersion:)` count derivation + field mapping.

**Modified — app:**
- `ios/MyClick/Store/Pocket/PocketJournal.swift` — add optional+defaulted `mode` + `clickRefs` to `PocketRecord`.
- `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` — widen `putUndecided` to accept `mode`/`clickRefs`; build + pass the stamp in `commit`.
- `ios/MyClick/Review/PhotoLibrarySaver.swift` — widen `PhotoSaving.save` to `save(_:stamp:)`; embed via `ProvenanceWriter` before `addResource`.
- `ios/MyClick/Viewfinder/ViewfinderModel.swift` — capture caller passes `mode: .capture` + `contributingClicks`.
- `ios/MyClick/ModeB/ModeBGate.swift` — widen `Decision.proceed` to carry the contributing `ClickRef`s.
- `ios/MyClick/ModeB/ModeBImporter.swift` — import caller passes `mode: .import` + the snapshot's contributing Click ids.
- `ios/MyClick/Review/ReviewQueue.swift` — degraded fallback builds a best-effort stamp and calls `save(_:stamp:)`.
- `ios/MyClick/ModeB/ImagePickers.swift` — add a Data-returning picker variant for the report.
- `ios/MyClick/Settings/SettingsView.swift` — a NavigationLink into `ProvenanceReportView` in the `#if MYCLICK_DEVELOPER` section.

**Modified — tests:**
- `ios/MyClickTests/PhotoLibrarySaverTests.swift` — update fakes/calls to the widened `save(_:stamp:)`.
- `ios/MyClickTests/Pocket/PocketJournalTests.swift` — `mode`/`clickRefs` persist round-trip + legacy-decodes-with-defaults.
- `ios/MyClickTests/ModeB/ModeBGateTests.swift` — gate carries the contributing refs.
- `ios/MyClickTests/ModeB/ModeBImporterTests.swift` — imported records carry `mode: .import` + the contributing ids.

**Docs / protocol (land via the docs-to-main + protocol-repo flow, NOT this code branch — Task 12):**
- `docs/adr/0013-unified-photo-provenance.md` (verified next free ADR number — see Task 12).
- `PROTOCOL.md` provenance section in the **public `myclick-protocol`** repo.
- `docs/myClick_founding_brief.md` + `CLAUDE.md` correction ("Mode B EXIF audit stamp / school feature" → unified provenance across both modes).
- `docs/library/library.json` + `python3 scripts/build-library.py` (register the new ADR/spec).

---

## Task 1 — `ProvenanceStamp` value type + pure codec

**Files**
- Create: `ios/MyClick/Provenance/ProvenanceStamp.swift`
- Test: `ios/MyClickTests/Provenance/ProvenanceStampTests.swift`

- [ ] **Step 1: Write the failing codec test.** Create `ios/MyClickTests/Provenance/ProvenanceStampTests.swift`:

```swift
import XCTest
@testable import MyClick

final class ProvenanceStampTests: XCTestCase {

    private let id1 = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let id2 = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    func test_roundTrip_preservesEveryField() throws {
        let ts = Date(timeIntervalSince1970: 1_750_000_000)   // a fixed ISO-8601-able instant
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1, id2],
                                    kept: 3, obscured: 2, timestamp: ts, appVersion: "734 · staging")
        let token = stamp.encode()
        let decoded = try XCTUnwrap(ProvenanceStamp(token: token))
        XCTAssertEqual(decoded.schemaVersion, stamp.schemaVersion)
        XCTAssertEqual(decoded.mode, .capture)
        XCTAssertEqual(Set(decoded.clickIDs), Set([id1, id2]))   // the FULL set, order-independent
        XCTAssertEqual(decoded.kept, 3)
        XCTAssertEqual(decoded.obscured, 2)
        XCTAssertEqual(decoded.timestamp.timeIntervalSince1970, ts.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(decoded.appVersion, "734 · staging")
    }

    func test_importMode_andEmptyClickSet_roundTrip() throws {
        let stamp = ProvenanceStamp(mode: .import, clickIDs: [],
                                    kept: 0, obscured: 5, timestamp: Date(timeIntervalSince1970: 1),
                                    appVersion: "1 · staging")
        let decoded = try XCTUnwrap(ProvenanceStamp(token: stamp.encode()))
        XCTAssertEqual(decoded.mode, .import)
        XCTAssertTrue(decoded.clickIDs.isEmpty)
        XCTAssertEqual(decoded.obscured, 5)
    }

    func test_schemaVersion_isFirst_soAnUnknownFutureVersionStillParsesKnownFields() throws {
        // The reader keys on `v`; a higher v with extra trailing fields must still surface what it knows.
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1], kept: 1, obscured: 0,
                                    timestamp: Date(timeIntervalSince1970: 2), appVersion: "x")
        var json = try JSONSerialization.jsonObject(with: Data(stamp.encode().utf8)) as! [String: Any]
        json["v"] = 999            // a future schema
        json["sig"] = "deadbeef"   // a future field the current build does not know
        let future = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        let decoded = try XCTUnwrap(ProvenanceStamp(token: future))
        XCTAssertEqual(decoded.schemaVersion, 999)
        XCTAssertEqual(decoded.kept, 1)
    }

    func test_malformedToken_decodesToNil() {
        XCTAssertNil(ProvenanceStamp(token: ""))
        XCTAssertNil(ProvenanceStamp(token: "not json"))
        XCTAssertNil(ProvenanceStamp(token: "{\"mode\":\"c\"}"))   // missing v and required fields
    }
}
```

- [ ] **Step 2: Run it; expect FAIL (no such type `ProvenanceStamp`).**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceStampTests
```
Expected: compile failure — `cannot find 'ProvenanceStamp' in scope`.

- [ ] **Step 3: Write the minimal implementation.** Create `ios/MyClick/Provenance/ProvenanceStamp.swift`:

```swift
import Foundation

/// The identity-free provenance stamp written into every developed photo (capture or import).
/// No name, no biometric, no location — only counts, opaque Click ids, mode, time, and the app
/// version. The codec is pure (no I/O); `ProvenanceWriter`/`ProvenanceReader` carry it in/out of
/// the JPEG. The schema version is FIRST so a future build can drop in a signature or new field with
/// no migration — an unknown-version token still surfaces the fields this build understands.
struct ProvenanceStamp: Equatable {

    /// `c` (Mode A capture) or `i` (Mode B import). The compact wire token uses the single-letter form.
    enum Mode: String, Equatable {
        case capture = "c"
        case `import` = "i"
    }

    /// Bump only on a breaking schema change. Adding a field (e.g. a signature) does NOT bump it — a
    /// new optional field is forward/backward tolerant via the codec below.
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let mode: Mode
    /// The FULL set of contributing Click ids (opaque UUIDs, no names). Empty when nothing contributed.
    let clickIDs: [UUID]
    let kept: Int
    let obscured: Int
    let timestamp: Date
    /// `BuildInfo.number` + environment, e.g. "734 · staging". Free-form; carried verbatim.
    let appVersion: String

    init(schemaVersion: Int = currentSchemaVersion, mode: Mode, clickIDs: [UUID],
         kept: Int, obscured: Int, timestamp: Date, appVersion: String) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.clickIDs = clickIDs
        self.kept = kept
        self.obscured = obscured
        self.timestamp = timestamp
        self.appVersion = appVersion
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Encode to a compact, self-contained JSON token. `v` first by convention (the reader keys on it).
    func encode() -> String {
        let obj: [String: Any] = [
            "v": schemaVersion,
            "mode": mode.rawValue,
            "clicks": clickIDs.map { $0.uuidString },
            "kept": kept,
            "obscured": obscured,
            "ts": Self.iso.string(from: timestamp),
            "app": appVersion,
        ]
        // sortedKeys keeps `v` deterministically placed and the token stable for tests.
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Parse a token. Returns nil on any malformation — never throws — so a reader treats an absent or
    /// foreign stamp as "no stamp", not an error. An unknown future `v` still parses the known fields.
    init?(token: String) {
        guard let data = token.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = obj["v"] as? Int,
              let modeRaw = obj["mode"] as? String, let mode = Mode(rawValue: modeRaw),
              let kept = obj["kept"] as? Int,
              let obscured = obj["obscured"] as? Int,
              let tsRaw = obj["ts"] as? String, let ts = Self.iso.date(from: tsRaw),
              let app = obj["app"] as? String
        else { return nil }
        let clickStrings = (obj["clicks"] as? [String]) ?? []
        self.init(schemaVersion: v, mode: mode, clickIDs: clickStrings.compactMap(UUID.init(uuidString:)),
                  kept: kept, obscured: obscured, timestamp: ts, appVersion: app)
    }
}
```

- [ ] **Step 4: Run it; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceStampTests
```
Expected: 4 tests pass.

- [ ] **Step 5: Commit.**
```
git add ios/MyClick/Provenance/ProvenanceStamp.swift ios/MyClickTests/Provenance/ProvenanceStampTests.swift
git commit -m "Add ProvenanceStamp value type and pure codec"
```

---

## Task 2 — `ProvenanceWriter` + `ProvenanceReader` (ImageIO, EXIF + XMP)

**Files**
- Create: `ios/MyClick/Provenance/ProvenanceNamespace.swift`
- Create: `ios/MyClick/Provenance/ProvenanceWriter.swift`
- Create: `ios/MyClick/Provenance/ProvenanceReader.swift`
- Test: `ios/MyClickTests/Provenance/ProvenanceWriterReaderTests.swift`

- [ ] **Step 1: Write the failing round-trip test.** Create `ios/MyClickTests/Provenance/ProvenanceWriterReaderTests.swift`:

```swift
import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import MyClick

final class ProvenanceWriterReaderTests: XCTestCase {

    private let clickID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

    /// A real, decodable JPEG with a known orientation set in its EXIF — built once with ImageIO so the
    /// round-trip runs against genuine JPEG bytes (not a fake), exactly like the develop path produces.
    private func jpeg(orientation: Int = 6, w: Int = 16, h: Int = 16) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        let props: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func sampleStamp() -> ProvenanceStamp {
        ProvenanceStamp(mode: .import, clickIDs: [clickID], kept: 2, obscured: 1,
                        timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging")
    }

    func test_writeThenRead_roundTripsTheStamp() throws {
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg())
        let read = try XCTUnwrap(ProvenanceReader.read(from: stamped))
        XCTAssertEqual(read.mode, .import)
        XCTAssertEqual(read.clickIDs, [clickID])
        XCTAssertEqual(read.kept, 2)
        XCTAssertEqual(read.obscured, 1)
    }

    func test_unstampedJPEG_readsAsNil() throws {
        XCTAssertNil(ProvenanceReader.read(from: jpeg()))
    }

    func test_exifContainer_carriesTheToken_independently() throws {
        // Prove EXIF holds the token on its own: read the EXIF UserComment directly and parse it.
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg())
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as! [CFString: Any]
        let comment = try XCTUnwrap(exif[kCGImagePropertyExifUserComment] as? String)
        XCTAssertNotNil(ProvenanceStamp(token: comment))
    }

    func test_xmpContainer_carriesTheToken_independently() throws {
        // Prove XMP holds the token on its own: walk the CGImageMetadata under the myClick namespace.
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg())
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let meta = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(src, 0, nil))
        let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
        let tag = try XCTUnwrap(CGImageMetadataCopyTagWithPath(meta, nil, path))
        let value = try XCTUnwrap(CGImageMetadataTagCopyValue(tag) as? String)
        XCTAssertNotNil(ProvenanceStamp(token: value))
    }

    func test_orientation_isPreserved_afterStamping() throws {
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg(orientation: 6))
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        XCTAssertEqual(props[kCGImagePropertyOrientation] as? Int, 6)   // not rotated, not stripped
    }
}
```

- [ ] **Step 2: Run it; expect FAIL (no `ProvenanceWriter`/`ProvenanceReader`/`ProvenanceNamespace`).**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceWriterReaderTests
```
Expected: compile failure — `cannot find 'ProvenanceWriter' in scope`.

- [ ] **Step 3: Write the namespace constants.** Create `ios/MyClick/Provenance/ProvenanceNamespace.swift`:

```swift
import Foundation

/// The single source of truth for where the provenance token lives in the two metadata containers, so
/// the writer and reader can never drift. The XMP namespace is the no-migration home for the future
/// optional signature (a sibling property under the same prefix).
enum ProvenanceNamespace {
    /// The custom XMP namespace URI. MUST end in a separator so registered paths resolve.
    static let xmpURI = "https://myclickapp.com/ns/provenance/1.0/"
    /// The XMP prefix bound to the URI for the registered namespace.
    static let xmpPrefix = "myclick"
    /// The XMP property under that prefix that holds the token string.
    static let xmpProperty = "provenance"
}
```

- [ ] **Step 4: Write the writer.** Create `ios/MyClick/Provenance/ProvenanceWriter.swift`:

```swift
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bakes a `ProvenanceStamp` into JPEG bytes BEFORE they reach `PHAssetCreationRequest` (which writes
/// only the Photos DB, lost on export). The token goes into BOTH containers redundantly: EXIF
/// `UserComment` (best-surviving universal in-file string) and a custom XMP property (the layer modern
/// pipelines preserve). The source image's own properties — orientation above all — are carried through,
/// so stamping never rotates or strips the photo. Pure ImageIO; the round-trip with `ProvenanceReader`
/// is the guarantee.
enum ProvenanceWriter {
    struct WriteError: Error {}

    static func embed(_ stamp: ProvenanceStamp, into jpeg: Data) throws -> Data {
        let token = stamp.encode()

        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil) else { throw WriteError() }

        // Carry the source's own properties forward, then OVERLAY the EXIF UserComment. We merge into the
        // existing EXIF sub-dictionary so orientation and any camera fields survive untouched.
        var props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        var exif = (props[kCGImagePropertyExifDictionary] as? [CFString: Any]) ?? [:]
        exif[kCGImagePropertyExifUserComment] = token
        props[kCGImagePropertyExifDictionary] = exif

        // Build the XMP metadata: register the myClick namespace + prefix, then set the property.
        guard let mutableMeta = CGImageMetadataCreateMutable() as CGMutableImageMetadata? else { throw WriteError() }
        guard CGImageMetadataRegisterNamespaceForPrefix(
            mutableMeta, ProvenanceNamespace.xmpURI as CFString,
            ProvenanceNamespace.xmpPrefix as CFString, nil) else { throw WriteError() }
        let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
        guard CGImageMetadataSetValueWithPath(mutableMeta, nil, path, token as CFString) else { throw WriteError() }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil) else { throw WriteError() }
        // AddImageAndMetadata attaches the XMP; the EXIF overlay rides in `props`. One destination, both
        // containers. Source properties (orientation) are preserved by passing them through.
        CGImageDestinationAddImageFromSource(dest, src, 0, props as CFDictionary)
        guard CGImageDestinationCopyImageSource(dest, src, nil, nil) || true else { throw WriteError() }
        // The simplest correct path that sets BOTH: re-emit the image with merged props AND attach metadata.
        guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw WriteError() }
        let out2 = NSMutableData()
        guard let dest2 = CGImageDestinationCreateWithData(
            out2, UTType.jpeg.identifier as CFString, 1, nil) else { throw WriteError() }
        CGImageDestinationAddImageAndMetadata(dest2, image, mutableMeta, props as CFDictionary)
        guard CGImageDestinationFinalize(dest2) else { throw WriteError() }
        return out2 as Data
    }
}
```

> Note for the implementer: the `AddImageFromSource`/`CopyImageSource` lines above are scaffolding kept only to make the intent explicit during green; the load-bearing path is the `out2`/`dest2` block — `CGImageDestinationAddImageAndMetadata(dest2, image, mutableMeta, props)`, which sets the XMP (via `mutableMeta`) and the EXIF `UserComment` + orientation (via `props`) in one finalize. Collapse to just the `out2` block in the refactor step; the test pins both containers so the collapse is safe.

- [ ] **Step 5: Write the reader.** Create `ios/MyClick/Provenance/ProvenanceReader.swift`:

```swift
import Foundation
import ImageIO

/// The inverse of `ProvenanceWriter`. Tries XMP first (the richer, modern-pipeline-preserved container),
/// then EXIF `UserComment`. Returns nil when no myClick stamp is present — an unstamped or foreign photo
/// is "no stamp found", never an error (the report says so honestly).
enum ProvenanceReader {

    static func read(from imageData: Data) -> ProvenanceStamp? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil) else { return nil }

        // 1) XMP first.
        if let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
            if let tag = CGImageMetadataCopyTagWithPath(meta, nil, path),
               let value = CGImageMetadataTagCopyValue(tag) as? String,
               let stamp = ProvenanceStamp(token: value) {
                return stamp
            }
        }

        // 2) EXIF UserComment fallback.
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let comment = exif[kCGImagePropertyExifUserComment] as? String,
           let stamp = ProvenanceStamp(token: comment) {
            return stamp
        }

        return nil
    }
}
```

- [ ] **Step 6: Run it; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceWriterReaderTests
```
Expected: 6 tests pass. If `test_orientation_isPreserved` fails, the merged `props` did not carry `kCGImagePropertyOrientation` — confirm the source-properties copy precedes the EXIF overlay.

- [ ] **Step 7: Refactor — collapse the writer to the single load-bearing block.** Reduce `embed` to only the `out2`/`dest2` path (drop the scaffolding `AddImageFromSource`/`CopyImageSource` lines), rename `out2`→`out`, `dest2`→`dest`. Re-run Step 6; expect the same 6 passes.

- [ ] **Step 8: Commit.**
```
git add ios/MyClick/Provenance/ProvenanceNamespace.swift ios/MyClick/Provenance/ProvenanceWriter.swift ios/MyClick/Provenance/ProvenanceReader.swift ios/MyClickTests/Provenance/ProvenanceWriterReaderTests.swift
git commit -m "Add ProvenanceWriter and ProvenanceReader embedding the stamp in EXIF and XMP"
```

---

## Task 3 — `PocketRecord`: optional+defaulted `mode` + `clickRefs`; widen `putUndecided`

**Files**
- Modify: `ios/MyClick/Store/Pocket/PocketJournal.swift`
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Test: `ios/MyClickTests/Pocket/PocketJournalTests.swift`

- [ ] **Step 1: Write the failing persistence test.** Append to `ios/MyClickTests/Pocket/PocketJournalTests.swift`:

```swift
    func test_modeAndClickRefs_persistAndDecodeRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pj-prov-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = PocketJournal(directory: dir, storeKey: SymmetricKey(size: .bits256))
        let id = UUID()
        let clickA = UUID(); let clickB = UUID()
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: Date(), decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: Data([1, 2, 3]), originalBlob: "\(id).orig.enc",
            renderBlob: "\(id).render.enc", thumbnailBlob: "\(id).thumb.enc",
            faces: [], displayOrder: 1.0, mode: "i", clickRefs: [clickA, clickB])
        try journal.upsert(record)
        let loaded = try XCTUnwrap(journal.loadOne(id))
        XCTAssertEqual(loaded.mode, "i")
        XCTAssertEqual(Set(loaded.clickRefs ?? []), Set([clickA, clickB]))
    }

    func test_legacySidecarWithoutProvenanceFields_decodesWithDefaults() throws {
        // A sidecar JSON written BEFORE these fields existed must decode to nil mode / nil clickRefs.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pj-legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = SymmetricKey(size: .bits256)
        let journal = PocketJournal(directory: dir, storeKey: key)
        let id = UUID()
        let legacyJSON = """
        {"id":"\(id.uuidString)","state":"undecided","createdAt":0,"savedToPhotos":false,
         "wrappedContentKey":"AQID","originalBlob":"o","renderBlob":"r","faces":[]}
        """
        let ciphertext = try BlobCrypto.seal(Data(legacyJSON.utf8), with: key)
        try ciphertext.write(to: dir.appendingPathComponent("\(id)\(PocketJournal.sidecarSuffix)"))
        let loaded = try XCTUnwrap(journal.loadOne(id))
        XCTAssertNil(loaded.mode)
        XCTAssertNil(loaded.clickRefs)
    }
```

- [ ] **Step 2: Run it; expect FAIL (extra `mode:`/`clickRefs:` args to `PocketRecord`).**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PocketJournalTests
```
Expected: compile failure — `extra arguments at positions 'mode', 'clickRefs' in call`.

- [ ] **Step 3: Add the fields.** In `ios/MyClick/Store/Pocket/PocketJournal.swift`, inside `struct PocketRecord`, after `var displayOrder: Double? = nil`:

```swift
    /// The capture MODE this photo was sealed under — "c" (Mode A capture) or "i" (Mode B import) —
    /// the source of the provenance stamp's `mode`. OPTIONAL (defaulted nil) so legacy sidecars written
    /// before unified provenance decode cleanly: a nil `mode` is a pre-provenance record (its develop
    /// still stamps, falling back to capture). Privacy-inert review-UX metadata riding inside the
    /// already-encrypted per-item sidecar; it crosses no device boundary.
    var mode: String? = nil

    /// The FULL set of opaque Click ids that contributed to recognition for this photo (no names) — the
    /// source of the stamp's `clicks`. OPTIONAL (defaulted nil) so legacy sidecars decode cleanly: a nil
    /// `clickRefs` stamps with an empty Click set. The ids are opaque UUIDs already known on-device at
    /// recognition time; no name, roster, or biometric is stored here, and nothing crosses a server
    /// boundary (the stamp materialises only inside the JPEG the user chooses to develop).
    var clickRefs: [UUID]? = nil
```

- [ ] **Step 4: Widen `putUndecided`.** In `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`, change the signature and the `PocketRecord(...)` build:

```swift
    func putUndecided(original: CGImage, render: CGImage, faces: [FaceRecord],
                      mode: String? = nil, clickRefs: [UUID]? = nil) throws -> UUID {
```
and in the `let record = PocketRecord(...)` initializer, append `mode: mode, clickRefs: clickRefs` after `displayOrder: order`. The `= nil` defaults keep every existing caller compiling unchanged.

- [ ] **Step 5: Run it; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PocketJournalTests
```
Expected: the two new tests pass; all pre-existing PocketJournal tests still pass.

- [ ] **Step 6: Commit.**
```
git add ios/MyClick/Store/Pocket/PocketJournal.swift ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/PocketJournalTests.swift
git commit -m "Persist provenance mode and clickRefs on PocketRecord with legacy-safe defaults"
```

---

## Task 4 — Pure stamp assembly: `ProvenanceStamp.from(record:appVersion:)`

**Files**
- Modify: `ios/MyClick/Provenance/ProvenanceStamp.swift`
- Test: `ios/MyClickTests/Provenance/ProvenanceStampAssemblyTests.swift`

- [ ] **Step 1: Write the failing assembly test.** Create `ios/MyClickTests/Provenance/ProvenanceStampAssemblyTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class ProvenanceStampAssemblyTests: XCTestCase {

    private func face(match: Bool, hidden: Bool) -> FaceRecord {
        FaceRecord(rect: .zero, isMatch: match, isHidden: hidden, source: "detected", shape: "rect")
    }

    private func record(mode: String?, clickRefs: [UUID]?, faces: [FaceRecord]) -> PocketRecord {
        let id = UUID()
        return PocketRecord(id: id, state: .stamped, createdAt: Date(timeIntervalSince1970: 1_750_000_000),
                            decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data(),
                            originalBlob: "o", renderBlob: "r", thumbnailBlob: nil, faces: faces,
                            displayOrder: 1, mode: mode, clickRefs: clickRefs)
    }

    func test_countsDerivedFromFinalFaceSet() {
        // 2 kept (matched + not hidden), 3 obscured (hidden) — mirrors keptYoursCount / hiddenCount.
        let faces = [face(match: true, hidden: false), face(match: true, hidden: false),
                     face(match: false, hidden: true), face(match: true, hidden: true),
                     face(match: false, hidden: true)]
        let stamp = ProvenanceStamp.from(record: record(mode: "i", clickRefs: [], faces: faces),
                                         appVersion: "734 · staging")
        XCTAssertEqual(stamp.kept, 2)
        XCTAssertEqual(stamp.obscured, 3)
        XCTAssertEqual(stamp.mode, .import)
        XCTAssertEqual(stamp.appVersion, "734 · staging")
    }

    func test_clickRefsCarryThrough_andTimestampIsCreatedAt() {
        let a = UUID(); let b = UUID()
        let stamp = ProvenanceStamp.from(record: record(mode: "c", clickRefs: [a, b], faces: []),
                                         appVersion: "x")
        XCTAssertEqual(stamp.mode, .capture)
        XCTAssertEqual(Set(stamp.clickIDs), Set([a, b]))
        XCTAssertEqual(stamp.timestamp.timeIntervalSince1970, 1_750_000_000, accuracy: 1.0)
    }

    func test_nilModeDefaultsToCapture_andNilClickRefsToEmpty() {
        let stamp = ProvenanceStamp.from(record: record(mode: nil, clickRefs: nil, faces: []),
                                         appVersion: "x")
        XCTAssertEqual(stamp.mode, .capture)   // legacy / unset mode is a capture
        XCTAssertTrue(stamp.clickIDs.isEmpty)
    }
}
```

- [ ] **Step 2: Run it; expect FAIL (no `from(record:appVersion:)`).**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceStampAssemblyTests
```
Expected: compile failure — `type 'ProvenanceStamp' has no member 'from'`.

- [ ] **Step 3: Add the builder.** Append to `ProvenanceStamp` in `ios/MyClick/Provenance/ProvenanceStamp.swift`:

```swift
extension ProvenanceStamp {
    /// Assemble a stamp from a sealed pocket record at develop time. Counts are RECOMPUTED here from the
    /// record's final face set (kept = matched-and-not-hidden, obscured = hidden) — the SAME derivation as
    /// `ReviewItem.keptYoursCount` / `hiddenCount` — so the stamp reflects the photo as actually developed
    /// and nothing extra is persisted for counts. A legacy/unset `mode` is treated as a capture; nil
    /// `clickRefs` becomes the empty set.
    static func from(record: PocketRecord, appVersion: String) -> ProvenanceStamp {
        let kept = record.faces.filter { $0.isMatch && !$0.isHidden }.count
        let obscured = record.faces.filter { $0.isHidden }.count
        let mode: Mode = (record.mode == "i") ? .import : .capture
        return ProvenanceStamp(mode: mode, clickIDs: record.clickRefs ?? [],
                               kept: kept, obscured: obscured,
                               timestamp: record.createdAt, appVersion: appVersion)
    }
}
```

- [ ] **Step 4: Run it; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceStampAssemblyTests
```
Expected: 3 tests pass.

- [ ] **Step 5: Commit.**
```
git add ios/MyClick/Provenance/ProvenanceStamp.swift ios/MyClickTests/Provenance/ProvenanceStampAssemblyTests.swift
git commit -m "Assemble ProvenanceStamp from a pocket record, recomputing counts at develop"
```

---

## Task 5 — Widen `PhotoSaving.save` to `save(_:stamp:)`; embed before `addResource`

**Files**
- Modify: `ios/MyClick/Review/PhotoLibrarySaver.swift`
- Test: `ios/MyClickTests/PhotoLibrarySaverTests.swift`

- [ ] **Step 1: Write the failing test asserting the embedded bytes.** In `ios/MyClickTests/PhotoLibrarySaverTests.swift`, extend `FakePhotoLibrary` to capture the written `Data`, and add a test. Change the fake's `performChanges` so the change block runs against a recorded resource — but since `PHAssetCreationRequest` can't run outside a real block, capture the bytes that `save` produces by having the saver hand them to the library through a recordable seam. Concretely, add to the fake:

```swift
        private(set) var savedData: Data?
```
and add a sample stamp + assertion test:

```swift
    func test_save_embedsTheProvenanceStampIntoTheWrittenBytes() async throws {
        let lib = RecordingPhotoLibrary(status: .authorized)
        let saver = PhotoLibrarySaver(library: lib)
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [UUID()], kept: 1, obscured: 0,
                                    timestamp: Date(timeIntervalSince1970: 1), appVersion: "734 · staging")
        try await saver.save(image(16, 16), stamp: stamp)
        let data = try XCTUnwrap(lib.savedData, "the saver must hand JPEG bytes to the library")
        let read = try XCTUnwrap(ProvenanceReader.read(from: data), "written bytes must carry the stamp")
        XCTAssertEqual(read.mode, .capture)
        XCTAssertEqual(read.kept, 1)
    }

    func test_save_withNilStamp_writesPlainJPEG_andReadsAsNoStamp() async throws {
        let lib = RecordingPhotoLibrary(status: .authorized)
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(image(16, 16), stamp: nil)   // unstamped is allowed (degraded edge)
        let data = try XCTUnwrap(lib.savedData)
        XCTAssertNil(ProvenanceReader.read(from: data))
    }
```
Add the recording fake (it captures the bytes the saver feeds the resource via a new `PhotoLibraryWriting` capability — see Step 3):

```swift
    private final class RecordingPhotoLibrary: PhotoLibraryWriting {
        let status: PHAuthorizationStatus
        private(set) var savedData: Data?
        init(status: PHAuthorizationStatus) { self.status = status }
        func addAuthorizationStatus() -> PHAuthorizationStatus { status }
        func performChanges(_ changes: @escaping () -> Void) async throws { changes() }
        func recordResource(_ data: Data) { savedData = data }
    }
```

- [ ] **Step 2: Run it; expect FAIL (no `save(_:stamp:)`, no `recordResource`).**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PhotoLibrarySaverTests
```
Expected: compile failure — `incorrect argument label in call (have '_:stamp:', expected '_:')` and `value of type ... has no member 'recordResource'`.

- [ ] **Step 3: Widen the protocol and saver.** In `ios/MyClick/Review/PhotoLibrarySaver.swift`:

Add an optional recording hook to the protocol (defaulted so the real conformer ignores it) and widen `save`:

```swift
protocol PhotoSaving {
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws
}

protocol PhotoLibraryWriting {
    func addAuthorizationStatus() -> PHAuthorizationStatus
    func performChanges(_ changes: @escaping () -> Void) async throws
    /// Test seam: the saver reports the exact JPEG bytes it is about to add as a resource, so a fake can
    /// assert what was written without a real `PHAssetCreationRequest`. The production library ignores it.
    func recordResource(_ data: Data)
}

extension PhotoLibraryWriting {
    func recordResource(_ data: Data) {}   // default no-op; only the recording fake overrides it
}
```

Rewrite `PhotoLibrarySaver.save` to embed before the resource is added:

```swift
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {
        let status = library.addAuthorizationStatus()
        guard status != .denied, status != .restricted else { throw SaveError() }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { throw SaveError() }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw SaveError() }

        // Bake the provenance stamp into the JPEG bytes BEFORE Apple Photos sees them. PHAssetCreationRequest
        // does NOT embed custom fields into the file, so this must happen here, on the bytes. A nil stamp (a
        // degraded edge that could not assemble one) writes the plain JPEG unchanged — fail-open on the
        // stamp, never on the photo.
        let finalData: Data
        if let stamp {
            finalData = (try? ProvenanceWriter.embed(stamp, into: data as Data)) ?? (data as Data)
        } else {
            finalData = data as Data
        }
        library.recordResource(finalData)   // test seam (production: no-op)
        try await library.performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: finalData, options: nil)
        }
    }
```

- [ ] **Step 4: Update existing saver tests to the new label.** In each existing `try await saver.save(image())` call in `PhotoLibrarySaverTests.swift`, change to `try await saver.save(image(), stamp: nil)`. The `FakePhotoLibrary` already conforms (gets the default no-op `recordResource`).

- [ ] **Step 5: Run it; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PhotoLibrarySaverTests
```
Expected: the two new tests pass; all pre-existing saver tests still pass.

- [ ] **Step 6: Commit.**
```
git add ios/MyClick/Review/PhotoLibrarySaver.swift ios/MyClickTests/PhotoLibrarySaverTests.swift
git commit -m "Widen PhotoSaving.save to embed a provenance stamp before addResource"
```

---

## Task 6 — Capture caller: `ViewfinderModel.persistToPocket` passes `mode: .capture` + clicks

**Files**
- Modify: `ios/MyClick/Viewfinder/ViewfinderModel.swift`

> No new test file: `ViewfinderModel`'s capture path runs the real camera and is in the device-only test plan (the recognition/capture core is `MyClick-DeviceTests.xctestplan`, skipped on the sim CI runner). This task is a pure threading change verified by the project building green and the capture→develop stamp confirmed on-device in Task 11's device verification. The behaviour it threads is already covered by Task 3 (`putUndecided` arg) and Task 8 (`commit` stamping).

- [ ] **Step 1: Thread the context into the write.** In `persistToPocket` (~line 1091), inside the `Task.detached` closure, the call is currently:
```swift
return try store.putUndecided(original: original, render: render, faces: faces)
```
`contributingClicks` is `[BackendRosterProvider.ClickRef]` on the main-actor `self`. Capture its ids by value *before* the detached task (the closure must not touch main-actor `self`):

Immediately before `let writtenID: UUID? = await Task.detached(...)`, add:
```swift
        // The opaque Click ids contributing to recognition right now — the provenance stamp's Click set
        // for this capture (names never leave the device; only the ids ride into the sealed record).
        let clickIDs = contributingClicks.map(\.clickID)
```
and change the detached call to:
```swift
return try store.putUndecided(original: original, render: render, faces: faces,
                              mode: ProvenanceStamp.Mode.capture.rawValue, clickRefs: clickIDs)
```

- [ ] **Step 2: Build the app target; expect a clean build.**
```
cd ios && xcodegen generate && xcodebuild build -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```
Expected: build succeeds (no behaviour test here; the field threading is what changed).

- [ ] **Step 3: Run the full sim test plan to confirm nothing regressed.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```
Expected: the default plan passes (device-only tests are skipped by the plan, as before).

- [ ] **Step 4: Commit.**
```
git add ios/MyClick/Viewfinder/ViewfinderModel.swift
git commit -m "Stamp captures with mode .capture and the contributing Click ids"
```

---

## Task 7 — Import caller: carry contributing refs through `ModeBGate` into `ModeBImporter.persist`

**Files**
- Modify: `ios/MyClick/ModeB/ModeBGate.swift`
- Modify: `ios/MyClick/ModeB/ModeBImporter.swift`
- Test: `ios/MyClickTests/ModeB/ModeBGateTests.swift`
- Test: `ios/MyClickTests/ModeB/ModeBImporterTests.swift`

> The gate currently discards the snapshot's `contributing: [ClickRef]` (its `.proceed` only carries `roster` + `banner`). This task widens `.proceed` to also carry the contributing Click ids, then threads them into `putUndecided`.

- [ ] **Step 1: Write the failing gate test.** In `ios/MyClickTests/ModeB/ModeBGateTests.swift`, add:

```swift
    func test_ready_carriesTheContributingClickIDs() {
        let a = BackendRosterProvider.ClickRef(clickID: UUID(), name: "3B")
        let b = BackendRosterProvider.ClickRef(clickID: UUID(), name: "Marketing")
        let snap = BackendRosterProvider.RosterSnapshot(
            roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
            outcome: .ready(contributing: [a, b]))
        guard case .proceed(_, _, let clickIDs) = ModeBGate.decide(snap) else {
            return XCTFail("expected proceed")
        }
        XCTAssertEqual(Set(clickIDs), Set([a.clickID, b.clickID]))
    }

    func test_emptyRoster_proceedsWithNoClickIDs() {
        let snap = BackendRosterProvider.RosterSnapshot(roster: [], outcome: .emptyRoster)
        guard case .proceed(_, _, let clickIDs) = ModeBGate.decide(snap) else {
            return XCTFail("expected proceed")
        }
        XCTAssertTrue(clickIDs.isEmpty)
    }
```

- [ ] **Step 2: Write the failing importer test.** In `ios/MyClickTests/ModeB/ModeBImporterTests.swift`, add:

```swift
    func test_importedRecords_carryModeImport_andTheContributingClickIDs() async throws {
        let a = BackendRosterProvider.ClickRef(clickID: UUID(), name: "3B")
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(
            roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
            outcome: .ready(contributing: [a]))
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(), obscurer: PassThroughObscurer(),
                                     store: s, session: session)
        _ = await importer.importImages([img()])
        // Re-open the sealed sidecar and assert the provenance fields landed.
        let dir = self.dir!
        let journal = PocketJournal(directory: dir, storeKey: key.storeKey)
        let records = try journal.load()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].mode, "i")
        XCTAssertEqual(records[0].clickRefs, [a.clickID])
    }
```
> The existing `InMemoryStoreKeyProvider` exposes the store key; if its property name differs from `storeKey`, read it from the provider used by `store()` so the journal opens the same sidecars. (Confirm the provider's key accessor when implementing; the assertion is what matters.)

- [ ] **Step 3: Run both; expect FAIL.**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ModeBGateTests -only-testing:MyClickTests/ModeBImporterTests
```
Expected: compile failure on `.proceed(_, _, let clickIDs)` (the case has two associated values, not three) and the importer assertion fails (records carry nil mode/clickRefs).

- [ ] **Step 4: Widen the gate.** In `ios/MyClick/ModeB/ModeBGate.swift`, change `.proceed` to carry the ids and map them from the snapshot's `.ready(contributing:)`:

```swift
        case proceed(roster: [EnrolledPerson], banner: String?, clickIDs: [UUID])
```
and rewrite `decide`'s cases to pass `clickIDs`:
```swift
    static func decide(_ snapshot: BackendRosterProvider.RosterSnapshot) -> Decision {
        switch snapshot.outcome {
        case .ready(let contributing):
            return .proceed(roster: snapshot.roster, banner: nil, clickIDs: contributing.map(\.clickID))
        case .emptyRoster:
            return .proceed(roster: [], banner: "No one is opted in to the Click that applies here yet — everyone will be obscured.", clickIDs: [])
        case .decryptFailed, .premisesUnavailable:
            return .proceed(roster: [], banner: "Recognition data couldn't be loaded — everyone will be obscured. Try again when you're back online and on the premises.", clickIDs: [])
        case .outOfPremises:
            return .blocked(reason: "You can process these photos on the premises of the Click they belong to.")
        case .noCaptureClick:
            return .blocked(reason: "You don't have a Click you can capture under, so there's nothing to recognise against.")
        case .signedOut:
            return .blocked(reason: "Sign in to process photos.")
        }
    }
```

- [ ] **Step 5: Thread the ids through the importer.** In `ios/MyClick/ModeB/ModeBImporter.swift`:

In `importImages`, change the proceed binding and capture the ids:
```swift
        case .proceed(let roster, let banner, let clickIDs):
```
Pass `clickIDs` into `persist` (it crosses into the per-image loop unchanged — it is a value array). Change the `persist` call site:
```swift
                if let sealable, await persist(sealable, original: image, clickIDs: clickIDs) {
```
Widen `persist` and its detached `putUndecided`:
```swift
    private func persist(_ sealable: Sealable, original: CGImage, clickIDs: [UUID]) async -> Bool {
        let store = self.store
        let writtenID: UUID? = await Task.detached(priority: .userInitiated) {
            defer { sharedObscurerContext.clearCaches() }
            do {
                return try store.putUndecided(original: original, render: sealable.render,
                                              faces: sealable.faces,
                                              mode: ProvenanceStamp.Mode.import.rawValue,
                                              clickRefs: clickIDs)
            } catch {
                Self.log.error("Mode B: failed to write imported photo to the pocket — dropping it (still fail-closed; no unobscured original written)")
                return nil
            }
        }.value
        guard let id = writtenID else { return false }
        session.appendPersisted(id: id, render: sealable.render, faces: sealable.faces)
        return true
    }
```

- [ ] **Step 6: Run both; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ModeBGateTests -only-testing:MyClickTests/ModeBImporterTests
```
Expected: the new tests pass; all pre-existing ModeBGate/ModeBImporter tests still pass (their `case .proceed` matches now bind three values — update any pre-existing `case .proceed(let roster, let banner)` matches in those tests to `case .proceed(let roster, let banner, _)`).

- [ ] **Step 7: Commit.**
```
git add ios/MyClick/ModeB/ModeBGate.swift ios/MyClick/ModeB/ModeBImporter.swift ios/MyClickTests/ModeB/ModeBGateTests.swift ios/MyClickTests/ModeB/ModeBImporterTests.swift
git commit -m "Carry contributing Click ids through ModeBGate and stamp imports with mode .import"
```

---

## Task 8 — Commit seam: `EncryptedPocketStore.commit` builds the stamp and calls `save(_:stamp:)`

**Files**
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Test: `ios/MyClickTests/Pocket/EncryptedPocketStoreTests.swift` (or the existing commit test file — locate the file holding `commit` coverage; if none, add the test here)

- [ ] **Step 1: Write the failing commit test.** Add a test that develops a stamped record through a recording saver and asserts the stamp the saver received. Create/extend the pocket-store test file with:

```swift
    func test_commit_buildsStampFromRecord_andHandsItToTheSaver() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps-commit-\(UUID().uuidString)")
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        defer { try? FileManager.default.removeItem(at: dir) }

        // Seal an import record with one matched-kept face and one hidden face, under one Click.
        let click = UUID()
        let kept = ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2), isMatch: true, isHidden: false)
        let hidden = ReviewFace(rect: CGRect(x: 2, y: 2, width: 2, height: 2), isMatch: false, isHidden: true)
        let img = solidImage(8, 8)
        let id = try store.putUndecided(original: img, render: img,
                                        faces: [kept, hidden].map(FaceBridge.record),
                                        mode: "i", clickRefs: [click])
        try store.stamp(id)

        let saver = RecordingSaver()
        try await store.commit(using: saver)
        let stamp = try XCTUnwrap(saver.lastStamp)
        XCTAssertEqual(stamp.mode, .import)
        XCTAssertEqual(stamp.clickIDs, [click])
        XCTAssertEqual(stamp.kept, 1)
        XCTAssertEqual(stamp.obscured, 1)
    }

    private final class RecordingSaver: PhotoSaving {
        private(set) var lastStamp: ProvenanceStamp?
        func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { lastStamp = stamp }
    }

    private func solidImage(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }
```
> If `EncryptedPocketStoreTests.swift` already declares helper images / an `InMemoryStoreKeyProvider`, reuse them and drop the duplicates. Place the test in whichever existing pocket-store test class exercises `commit`.

- [ ] **Step 2: Run it; expect FAIL.**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/EncryptedPocketStoreTests
```
Expected: compile failure (`RecordingSaver` conforms to the new `save(_:stamp:)`, but `commit` still calls `saver.save(render)` without a stamp) — and once it compiles, `lastStamp` is nil because `commit` does not build a stamp.

- [ ] **Step 3: Build the stamp in `commit`.** In `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`, change the `commit` loop body:

```swift
    func commit(using saver: PhotoSaving) async throws {
        for record in try journal.load() where record.state == .stamped {
            if !record.savedToPhotos {
                let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
                let render = try ImageCodec.decode(
                    try BlobCrypto.open(try blobs.read(name: record.renderBlob), with: key))
                // Build the identity-free provenance stamp from the FULL record (mode + Click ids persisted by
                // the seal caller; kept/obscured RECOMPUTED here from the final face set — nothing extra stored).
                let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
                let stamp = ProvenanceStamp.from(record: record, appVersion: appVersion)
                try await saver.save(render, stamp: stamp)
                var updated = record
                updated.savedToPhotos = true
                try journal.upsert(updated)
            }
            try shred(record.id)
        }
    }
```

- [ ] **Step 4: Run it; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/EncryptedPocketStoreTests
```
Expected: the new test passes; pre-existing commit tests still pass.

- [ ] **Step 5: Commit.**
```
git add ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/EncryptedPocketStoreTests.swift
git commit -m "Build provenance stamp from the record at the develop commit seam"
```

---

## Task 9 — Fallback seam: `ReviewQueue.save` builds a best-effort stamp

**Files**
- Modify: `ios/MyClick/Review/ReviewQueue.swift`
- Test: `ios/MyClickTests/ReviewModelTests.swift` (or the existing ReviewQueue test file)

> The degraded fallback (used only when the encrypted pocket can't open) never went through the pocket, so there is no persisted mode/clickRefs to read. Build a best-effort stamp: mode `.capture`, counts from the in-memory `ReviewItem`, Click ids from the live recognition context handed to the queue.

- [ ] **Step 1: Locate the live Click context on `ReviewQueue`.** `ReviewQueue` must expose the contributing Click ids for the current recognition context (the fallback's only source). If the queue does not already hold them, add a stored property set by its owner (the viewfinder) alongside the existing recognition wiring:

```swift
    /// The opaque Click ids contributing to the live recognition context, mirrored from the viewfinder so
    /// the DEGRADED save path (pocket unavailable) can still stamp with the same Click set the healthy path
    /// reads off the pocket record. Best-effort: empty when no context is set. Names never enter here.
    var contributingClickIDs: [UUID] = []
```
(The viewfinder already publishes `contributingClicks`; set `reviewQueue.contributingClickIDs = contributingClicks.map(\.clickID)` wherever it currently updates the queue's recognition state — co-locate with the existing assignment.)

- [ ] **Step 2: Write the failing fallback test.** In the ReviewQueue test file, add:

```swift
    func test_fallbackSave_stampsWithCaptureMode_countsFromItem_andLiveClickIDs() async throws {
        let saver = RecordingSaver()
        let queue = ReviewQueue(saver: saver, obscurer: PassThroughObscurer())   // match the real init
        let click = UUID()
        queue.contributingClickIDs = [click]
        let kept = ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2), isMatch: true, isHidden: false)
        let hidden = ReviewFace(rect: CGRect(x: 2, y: 2, width: 2, height: 2), isMatch: false, isHidden: true)
        queue.enqueue(ReviewItem(id: UUID(), original: solidImage(8, 8), faces: [kept, hidden]))   // match the real enqueue API
        let ok = await queue.save()
        XCTAssertTrue(ok)
        let stamp = try XCTUnwrap(saver.lastStamp)
        XCTAssertEqual(stamp.mode, .capture)
        XCTAssertEqual(stamp.kept, 1)
        XCTAssertEqual(stamp.obscured, 1)
        XCTAssertEqual(stamp.clickIDs, [click])
    }

    private final class RecordingSaver: PhotoSaving {
        private(set) var lastStamp: ProvenanceStamp?
        func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { lastStamp = stamp }
    }
    private struct PassThroughObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { image }
    }
    private func solidImage(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }
```
> Match the real `ReviewQueue` initializer and enqueue API exactly (read them when implementing — the existing ReviewQueue tests show the constructed shape). The assertion (mode/counts/clicks on `lastStamp`) is the invariant under test.

- [ ] **Step 3: Run it; expect FAIL.**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ReviewQueueTests
```
Expected: `lastStamp` is nil — `save` still calls `saver.save(out)` with no stamp.

- [ ] **Step 4: Stamp the fallback save.** In `ios/MyClick/Review/ReviewQueue.swift`'s `save()`, replace `try await saver.save(out)` with a best-effort stamp:

```swift
        do {
            // DEGRADED fallback (pocket unavailable). Best-effort provenance: mode is capture (this path only
            // ever runs for a live capture), counts come from the in-memory item's final face set (the same
            // kept/obscured derivation the healthy path recomputes), and the Click ids come from the live
            // recognition context (the photo never went through the pocket, so there is no persisted ref).
            let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
            let stamp = ProvenanceStamp(
                mode: .capture,
                clickIDs: contributingClickIDs,
                kept: item.keptYoursCount,
                obscured: item.hiddenCount,
                timestamp: Date(),
                appVersion: appVersion)
            try await saver.save(out, stamp: stamp)
            if let i = items.firstIndex(where: { $0.id == item.id }) { items.remove(at: i) }
            clampIndex()
            lastDispatched = nil
            canUndo = false
            return true
        } catch {
            lastError = "Couldn't save this photo. It's still here to try again."
            return false
        }
```

- [ ] **Step 5: Run it; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ReviewQueueTests
```
Expected: the new test passes; pre-existing ReviewQueue tests still pass.

- [ ] **Step 6: Commit.**
```
git add ios/MyClick/Review/ReviewQueue.swift ios/MyClickTests/ReviewQueueTests.swift ios/MyClick/Viewfinder/ViewfinderModel.swift
git commit -m "Stamp the degraded fallback save with a best-effort provenance stamp"
```

---

## Task 10 — `ProvenanceReportView` + Data-returning picker variant (dev-only)

**Files**
- Modify: `ios/MyClick/ModeB/ImagePickers.swift` (add a Data-returning variant)
- Create: `ios/MyClick/Settings/ProvenanceReportView.swift`
- Modify: `ios/MyClick/Settings/SettingsView.swift`
- Test: `ios/MyClickTests/Provenance/ProvenanceReportTests.swift`

> The report needs RAW bytes (the existing pickers decode-and-drop, losing metadata). Add Data-returning pickers, and fold the batch aggregate as a pure function so it is unit-tested without UI.

- [ ] **Step 1: Write the failing aggregate test.** Create `ios/MyClickTests/Provenance/ProvenanceReportTests.swift`:

```swift
import XCTest
@testable import MyClick

final class ProvenanceReportTests: XCTestCase {

    private func stamp(_ mode: ProvenanceStamp.Mode, clicks: [UUID], kept: Int, obscured: Int, t: TimeInterval) -> ProvenanceStamp {
        ProvenanceStamp(mode: mode, clickIDs: clicks, kept: kept, obscured: obscured,
                        timestamp: Date(timeIntervalSince1970: t), appVersion: "734 · staging")
    }

    func test_aggregate_isHonestAboutAbsence_andFoldsCounts() {
        let a = UUID(); let b = UUID()
        // Three photos read: two stamped, one with no stamp (nil).
        let read: [ProvenanceStamp?] = [
            stamp(.capture, clicks: [a], kept: 2, obscured: 1, t: 100),
            stamp(.import, clicks: [a, b], kept: 0, obscured: 4, t: 300),
            nil,
        ]
        let agg = ProvenanceReport.aggregate(read)
        XCTAssertEqual(agg.total, 3)
        XCTAssertEqual(agg.stamped, 2)           // honest: 2 of 3 carried a stamp
        XCTAssertEqual(agg.totalKept, 2)
        XCTAssertEqual(agg.totalObscured, 5)
        XCTAssertEqual(agg.distinctClicks, Set([a, b]))
        XCTAssertEqual(agg.captureCount, 1)
        XCTAssertEqual(agg.importCount, 1)
        XCTAssertEqual(agg.earliest?.timeIntervalSince1970, 100)
        XCTAssertEqual(agg.latest?.timeIntervalSince1970, 300)
    }

    func test_aggregate_allUnstamped() {
        let agg = ProvenanceReport.aggregate([nil, nil])
        XCTAssertEqual(agg.total, 2)
        XCTAssertEqual(agg.stamped, 0)
        XCTAssertTrue(agg.distinctClicks.isEmpty)
        XCTAssertNil(agg.earliest)
    }
}
```

- [ ] **Step 2: Run it; expect FAIL (no `ProvenanceReport.aggregate`).**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceReportTests
```
Expected: compile failure — `cannot find 'ProvenanceReport' in scope`.

- [ ] **Step 3: Add the Data-returning pickers.** In `ios/MyClick/ModeB/ImagePickers.swift`, add variants that hand back raw `Data` (so the report can read metadata the decode step would drop):

```swift
/// Data-returning Photos picker for the provenance REPORT: the report reads metadata from the raw bytes,
/// which the decode-and-drop import pickers discard. Loads the full file representation (not a decoded
/// CGImage) so EXIF/XMP survives to the reader.
struct PhotosDataPicker: UIViewControllerRepresentable {
    let onPicked: ([Data]) -> Void
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 0
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([Data]) -> Void
        init(onPicked: @escaping ([Data]) -> Void) { self.onPicked = onPicked }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let providers = results.map(\.itemProvider)
            Task {
                var datas: [Data] = []
                for p in providers where p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let data = try? await p.loadImageData() { datas.append(data) }   // raw bytes, metadata intact
                }
                await MainActor.run { self.onPicked(datas) }
            }
        }
    }
}

/// Data-returning Files picker counterpart for the report.
struct FilesDataPicker: UIViewControllerRepresentable {
    let onPicked: ([Data]) -> Void
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: ([Data]) -> Void
        init(onPicked: @escaping ([Data]) -> Void) { self.onPicked = onPicked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPicked(urls.compactMap { try? Data(contentsOf: $0) })
        }
    }
}
```
The existing `private extension NSItemProvider { loadImageData() }` is reused (it already returns `Data?`); widen its access to `fileprivate` is unnecessary since both pickers live in the same file.

- [ ] **Step 4: Add the report model + view.** Create `ios/MyClick/Settings/ProvenanceReportView.swift`:

```swift
import SwiftUI

#if MYCLICK_DEVELOPER
/// The pure batch fold for the provenance report — unit-tested without UI. Honest about absence: photos
/// that read back nil count toward `total` but not `stamped`, so the report can say "N of M carried a
/// stamp" rather than pretending every photo had one.
enum ProvenanceReport {
    struct Aggregate {
        var total = 0
        var stamped = 0
        var totalKept = 0
        var totalObscured = 0
        var distinctClicks = Set<UUID>()
        var captureCount = 0
        var importCount = 0
        var earliest: Date?
        var latest: Date?
    }

    static func aggregate(_ read: [ProvenanceStamp?]) -> Aggregate {
        var agg = Aggregate()
        agg.total = read.count
        for case let stamp? in read {
            agg.stamped += 1
            agg.totalKept += stamp.kept
            agg.totalObscured += stamp.obscured
            agg.distinctClicks.formUnion(stamp.clickIDs)
            switch stamp.mode {
            case .capture: agg.captureCount += 1
            case .import: agg.importCount += 1
            }
            agg.earliest = [agg.earliest, stamp.timestamp].compactMap { $0 }.min()
            agg.latest = [agg.latest, stamp.timestamp].compactMap { $0 }.max()
        }
        return agg
    }
}

/// Dev-only on-demand provenance report (ADR-0004 — compiled out of the public build). Pick photos, read
/// their stamps back with `ProvenanceReader`, and show a per-photo + batch-aggregate readout. Click ids are
/// resolved to NAMES locally (via the live roster names), so the file stamp itself stays name-free.
struct ProvenanceReportView: View {
    /// id -> name resolver, injected from Settings (the same `contributingClicks`/Click-name source the app
    /// already holds on-device). A missing id falls back to its short uuid — never blank.
    let clickName: (UUID) -> String

    @State private var showPhotosPicker = false
    @State private var showFilesPicker = false
    @State private var stamps: [ProvenanceStamp?] = []

    private var aggregate: ProvenanceReport.Aggregate { ProvenanceReport.aggregate(stamps) }

    var body: some View {
        List {
            Section {
                Button("Read photos (camera roll)") { showPhotosPicker = true }
                Button("Read files") { showFilesPicker = true }
            } footer: {
                Text("Reads the in-file provenance stamp back from photos myClick developed. A photo with no stamp reads as \u{201C}no stamp found\u{201D} — not an error. The stamp survives a web-CMS upload and modern photo pipelines; server-side resizers and social platforms strip all metadata, so there the stamp is simply absent, never tampered.")
            }

            if !stamps.isEmpty {
                Section("Batch") {
                    LabeledContent("Stamped", value: "\(aggregate.stamped) of \(aggregate.total)")
                    LabeledContent("Kept", value: "\(aggregate.totalKept)")
                    LabeledContent("Obscured", value: "\(aggregate.totalObscured)")
                    LabeledContent("By mode", value: "\(aggregate.captureCount) capture · \(aggregate.importCount) import")
                    LabeledContent("Distinct Clicks", value: "\(aggregate.distinctClicks.count)")
                    if let e = aggregate.earliest, let l = aggregate.latest {
                        LabeledContent("Span", value: "\(e.formatted()) – \(l.formatted())")
                    }
                }
                Section("Per photo") {
                    ForEach(Array(stamps.enumerated()), id: \.offset) { _, stamp in
                        if let stamp {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stamp.mode == .capture ? "Capture" : "Import").font(.headline)
                                Text("Kept \(stamp.kept) · Obscured \(stamp.obscured)")
                                Text(stamp.clickIDs.map(clickName).joined(separator: ", "))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Text("\(stamp.timestamp.formatted()) · \(stamp.appVersion)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No stamp found — unknown provenance").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Provenance report")
        .sheet(isPresented: $showPhotosPicker) {
            PhotosDataPicker { datas in stamps = datas.map(ProvenanceReader.read(from:)) }
        }
        .sheet(isPresented: $showFilesPicker) {
            FilesDataPicker { datas in stamps = datas.map(ProvenanceReader.read(from:)) }
        }
    }
}
#endif
```

- [ ] **Step 5: Wire it into the dev Settings section.** In `ios/MyClick/Settings/SettingsView.swift`, inside the `#if MYCLICK_DEVELOPER` `Section`, mirroring the `NavigationLink("Accounts (dev)")` idiom, add after the "Export roster (JSON)" group:

```swift
                // On-demand provenance report (Mode B Plan 2). Reads the in-file stamp back from developed
                // photos and folds a batch aggregate. Dev-only; the read path promotes to a parent/school
                // surface later with no change. Click ids resolve to names locally — the file stamp stays
                // name-free.
                NavigationLink("Provenance report (dev)") {
                    ProvenanceReportView(clickName: { id in
                        viewfinder.contributingClicks.first(where: { $0.clickID == id })?.name
                            ?? String(id.uuidString.prefix(8))
                    })
                }
```

- [ ] **Step 6: Run the aggregate test; expect PASS.**
```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ProvenanceReportTests
```
Expected: 2 tests pass. Then build the app target to confirm the view compiles under `MYCLICK_DEVELOPER`:
```
cd ios && xcodebuild build -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```
Expected: clean build.

- [ ] **Step 7: Commit.**
```
git add ios/MyClick/ModeB/ImagePickers.swift ios/MyClick/Settings/ProvenanceReportView.swift ios/MyClick/Settings/SettingsView.swift ios/MyClickTests/Provenance/ProvenanceReportTests.swift
git commit -m "Add dev-only ProvenanceReportView with Data-returning pickers and batch aggregate"
```

---

## Task 11 — Full-suite green + device verification of the develop-and-export survival

**Files**
- None (verification only)

- [ ] **Step 1: Run the full default test plan on the sim; expect all PASS.**
```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```
Expected: every test in `MyClick.xctestplan` passes (the 11 device-only Vision/CoreML tests are skipped by the plan, as before).

- [ ] **Step 2: Device build (ASK CARL FIRST — never install to the iPhone without explicit per-session permission).** Once granted, build + install to the real device (real camera + real JPEG finalize; the sim's HEIC quirk is moot since output is JPEG, but capture itself is device-only):
```
cd ios && xcodegen generate
# then the project's device-install flow, reporting the new BuildInfo.number per the standing rule
```

- [ ] **Step 3: Device-truth checklist (numbered, scoped to this change).** On the device, in a `MYCLICK_DEVELOPER` build:
  1. Capture a photo with at least one recognised + one obscured face; develop it off the Light Table.
  2. In Settings → Developer → Provenance report (dev) → Read photos, pick the just-developed photo: it reads `Capture`, the correct kept/obscured counts, the contributing Click name(s), the develop timestamp, and `BuildInfo.number · staging`.
  3. Import a batch (Mode B) on the premises; develop; the report reads those as `Import` with the same Click context.
  4. In Apple Photos, "Export Unmodified Original" of a developed photo to Files, then read it back via the report's "Read files": the stamp survives.
  5. A non-myClick photo (any camera-roll original) reads as "No stamp found — unknown provenance", never an error.

- [ ] **Step 4: Report the build number to Carl** (per the standing rule — bump `BuildInfo.number`'s source via the normal build, report the value, confirm it shows bottom-right in the viewfinder).

> No commit — verification only.

---

## Task 12 — Protocol + brand deliverables (docs-to-main + protocol-repo flow, NOT this code branch)

**Files** (authored on a worktree off `main` for docs, and in the public `myclick-protocol` repo for PROTOCOL.md — never the code feature branch)
- Create: `docs/adr/0013-unified-photo-provenance.md`
- Modify (public `myclick-protocol` repo): `PROTOCOL.md` — add the provenance section
- Modify: `docs/myClick_founding_brief.md` (+ regenerate its PDF in the same commit per the PDF-tracks-markdown rule)
- Modify: `CLAUDE.md`
- Modify: `docs/library/library.json` (+ `python3 scripts/build-library.py`)

> These ship WITH the feature (the triggering feature owns its protocol/brand updates; protocol-spec-first), but they land via the documents-to-`main` flow and the separate public protocol repo — not on the code branch built in Tasks 1–11. Do them as a parallel docs commit, delegated to a docs sub-agent that commits direct to `main` via an ephemeral worktree.

- [ ] **Step 1: Verify the ADR number is still free, then author ADR-0013.** Confirm no `0013-*.md` exists yet and that `0013-unified-photo-provenance.md` is the reserved name (the Mode B spec §172 reserves it and notes the pre-existing 0012 collision is left as-is). Create `docs/adr/0013-unified-photo-provenance.md` with a TOC-first markdown body capturing: the decision (identity-free in-file stamp on every developed photo, both modes); the EXIF `UserComment` + XMP redundancy and the survival profile (survives web-CMS/DAM/Lightroom/export; absent-not-corrupted through PHP-GD resizers and social platforms); counts recomputed at develop; marker-not-court-proof with the optional signature as a no-migration forward extension; no infrastructure / no new server data-flow. Reference ADR-0005 (capture-on-disk posture) and ADR-0008 (pocket sidecars).

- [ ] **Step 2: Author the PROTOCOL.md provenance section (public `myclick-protocol` repo).** Define the stamp schema (field table from the spec §3, schema-version-first), the two containers (EXIF tag 0x9286 `UserComment`; XMP namespace `https://myclickapp.com/ns/provenance/1.0/`), the write order (bake into JPEG bytes before `PHAssetCreationRequest`), and the read/verify procedure (XMP first, then EXIF; absent → "no stamp", never tampered). Note the optional per-photo signature as a forward extension under the same XMP namespace. This commits in the public protocol repo (Carl pushes public-repo changes per the 3-repos rule) — leave it staged/local-unpushed if Carl owns the public push, as with the streaming §11 precedent.

- [ ] **Step 3: Correct the founding brief + CLAUDE.md.** In `docs/myClick_founding_brief.md`, replace the narrower "Mode B is the explicit exception" / "EXIF `Processed via myClick` audit stamp as a school feature" framing with unified provenance across BOTH modes, and add the in-file, identity-free, on-device-only stamp (with its honest survival limits) to the "what we store" posture copy. Regenerate the brief's PDF in the same commit (PDF-tracks-markdown rule). In `CLAUDE.md`, update the Mode A/Mode B descriptions and architecture principles to state that every developed photo carries the identity-free provenance stamp.

- [ ] **Step 4: Register the new ADR (and this spec/plan) in the Library.** Add a line for `0013-unified-photo-provenance.md` (and the provenance design spec + this plan) to `docs/library/library.json` under the right group, then `python3 scripts/build-library.py`. Confirm nothing is orphaned.

- [ ] **Step 5: Commit the docs to `main` (ephemeral worktree off `main`), pull `main` back into Carl's working tree.** No emoji in the commit message. Example:
```
git add docs/adr/0013-unified-photo-provenance.md docs/myClick_founding_brief.md docs/myClick_founding_brief.pdf CLAUDE.md docs/library/library.json docs/library/index.html
git commit -m "Document unified photo provenance: ADR-0013, founding brief, CLAUDE.md, Library"
```
(PROTOCOL.md lands in the public `myclick-protocol` repo separately, per the 3-repos rule.)
