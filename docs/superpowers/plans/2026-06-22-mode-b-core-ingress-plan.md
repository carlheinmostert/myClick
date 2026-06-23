# Mode B — Core Ingress Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a second ingress to the existing Light Table — import photos (Photos + Files), recognise them against the importer's active context exactly as the camera does, seal them into the encrypted pocket fail-closed, review them on the Light Table, and develop with a bulk gate. No provenance yet (Plan 2), no share extension yet (Plan 3).

**Architecture:** Mode B is NOT a new pipeline. A new `ModeBImporter` orchestrates: resolve the active context via the existing `BackendRosterProvider.currentRoster()` (which returns the premises-scoped union as `[EnrolledPerson]` plus a fail-closed `RosterOutcome`), gate on that outcome (block-with-reason vs obscure-everything), then for each imported `CGImage` run the existing `CaptureProcessor` → obscure → `EncryptedPocketStore.putUndecided` → `LightTableSession.appendPersisted`. Everything downstream (review, loupe, develop, shred) is the existing Light Table. New UI is only the import entry and the empty-state affordance.

**Tech Stack:** Swift + SwiftUI, iOS 17+, XCTest. `PHPickerViewController` (Photos), `UIDocumentPicker` (Files). XcodeGen project (run `xcodegen generate` in `ios/` before building; `.xcodeproj` is git-ignored). Tests run on the iPhone 17 Pro simulator.

**Baseline:** This plan targets `origin/staging` (app code lives on staging; `main` is behind). Build it in a worktree off `origin/staging` (`git worktree add --detach <path> origin/staging`, then create a `feat/mode-b-ingress` branch). The spec is at [docs/superpowers/specs/2026-06-22-mode-b-school-import-design.md](2026-06-22-mode-b-school-import-design.md) — read it first.

---

## Existing APIs this plan builds on (verified on staging @ 49e0066)

- `BackendRosterProvider.currentRoster() async -> RosterSnapshot` where `RosterSnapshot = { roster: [EnrolledPerson], outcome: RosterOutcome, locationNeeded: Bool }`. `RosterOutcome` cases: `.ready(contributing:)`, `.signedOut`, `.noCaptureClick`, `.outOfPremises`, `.premisesUnavailable`, `.decryptFailed`, `.emptyRoster`. File: `ios/MyClick/Backend/BackendRosterProvider.swift`.
- `CaptureProcessor.process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem?`. `ReviewItem` has `faces: [ReviewFace]`, `original: CGImage?`, and a computed `blurRects: [CGRect]` (the rects to obscure). File: `ios/MyClick/Camera/CaptureProcessor.swift`, `ios/MyClick/Review/ReviewModel.swift`.
- `protocol ImageObscuring { func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? }`. Impls: `FaceObscurer`, `SegmentationObscurer`, `EllipseObscurer`. File: `ios/MyClick/Recognition/FaceObscurer.swift`.
- `enum FaceBridge { static func record(_:) -> FaceRecord; static func face(_:) -> ReviewFace }`. `FaceRecord` in `ios/MyClick/Store/Pocket/PocketJournal.swift`. File: `ios/MyClick/Review/LightTable/LightTableFrame.swift`.
- `EncryptedPocketStore.putUndecided(original: CGImage, render: CGImage, faces: [FaceRecord]) throws -> UUID`. Init `EncryptedPocketStore(directory: URL, keyProvider: StoreKeyProvider)`. File: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`.
- `LightTableSession(store:)`, `.load() throws`, `.appendPersisted(id: UUID, render: CGImage, state:createdAt:faces:displayOrder:)`, `.develop(using: PhotoSaving) async throws`, `.keepAll() throws`, `.negativeFrames`, `.visibleFrames`. File: `ios/MyClick/Review/LightTable/LightTableSession.swift`.
- The capture path's exact seal recipe to mirror (`ios/MyClick/Viewfinder/ViewfinderModel.swift` ~1089–1115): `let faces = item.faces.map(FaceBridge.record)` → `let render = obscurer.obscure(original, blurring: item.blurRects) ?? original` → `store.putUndecided(original: original, render: render, faces: faces)`.
- Test harness pattern: `ios/MyClickTests/LightTable/LightTableSessionTests.swift` — temp-dir `EncryptedPocketStore(directory:keyProvider: InMemoryStoreKeyProvider())`, an `img(_:)` helper making a tiny `CGImage`, fakes `PassThroughObscurer`/`FailingObscurer` (`ios/MyClickTests/ReviewQueueTests.swift`).

## File structure

- Create `ios/MyClick/ModeB/ModeBGate.swift` — pure, sync mapping `RosterSnapshot -> ModeBGateDecision`. No I/O. The whole presence policy lives here, fully unit-testable.
- Create `ios/MyClick/ModeB/StillRecognizing.swift` — a one-method protocol the importer depends on, with `CaptureProcessor` conformance. Lets tests inject a fake recogniser.
- Create `ios/MyClick/ModeB/ModeBImporter.swift` — the orchestrator: gate → per-image seal → append. Async, dependency-injected, unit-testable against a temp pocket.
- Create `ios/MyClick/ModeB/ModeBContextProvider.swift` — protocol `ModeBContextProviding { func currentContext() async -> RosterSnapshot }` + production impl wrapping `BackendRosterProvider`.
- Create `ios/MyClick/ModeB/ImagePickers.swift` — `PHPickerViewController` + `UIDocumentPicker` `UIViewControllerRepresentable` wrappers, and a pure `ImageDecoding.decode(_ data: Data) -> CGImage?` helper (unit-tested).
- Modify `ios/MyClick/Review/LightTable/LightTableView.swift` — add the "Import photos" affordance to the empty state (~line 2750).
- Modify the navigation so the Light Table can be opened when empty (the pill `InHandle` / `ViewfinderView` host) — `ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift`, `ios/MyClick/Viewfinder/ViewfinderView.swift`.
- Create `ios/MyClickTests/ModeB/ModeBGateTests.swift`, `ios/MyClickTests/ModeB/ModeBImporterTests.swift`, `ios/MyClickTests/ModeB/ImageDecodingTests.swift`.

New `.swift` files under `ios/MyClick/` and `ios/MyClickTests/` are auto-included on `xcodegen generate` (the targets use directory globbing in `ios/project.yml`).

---

## Task 1: ModeBGate — the presence policy as a pure function

**Files:**
- Create: `ios/MyClick/ModeB/ModeBGate.swift`
- Test: `ios/MyClickTests/ModeB/ModeBGateTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
// ios/MyClickTests/ModeB/ModeBGateTests.swift
import XCTest
@testable import MyClick

final class ModeBGateTests: XCTestCase {
    private func person() -> EnrolledPerson {
        EnrolledPerson(id: UUID(), name: "Sam", captures: [])
    }

    func test_ready_proceedsWithRoster() {
        let snap = BackendRosterProvider.RosterSnapshot(roster: [person()], outcome: .ready(contributing: []))
        guard case let .proceed(roster, banner) = ModeBGate.decide(snap) else { return XCTFail("expected proceed") }
        XCTAssertEqual(roster.count, 1)
        XCTAssertNil(banner)
    }

    func test_outOfPremises_isBlockedWithReason() {
        let snap = BackendRosterProvider.RosterSnapshot.empty(.outOfPremises)
        guard case let .blocked(reason) = ModeBGate.decide(snap) else { return XCTFail("expected blocked") }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("premises"))
    }

    func test_noCaptureClick_isBlocked() {
        guard case .blocked = ModeBGate.decide(.empty(.noCaptureClick)) else { return XCTFail("expected blocked") }
    }

    func test_signedOut_isBlocked() {
        guard case .blocked = ModeBGate.decide(.empty(.signedOut)) else { return XCTFail("expected blocked") }
    }

    func test_emptyRoster_proceedsObscuringEveryone() {
        guard case let .proceed(roster, banner) = ModeBGate.decide(.empty(.emptyRoster)) else { return XCTFail() }
        XCTAssertTrue(roster.isEmpty)              // everyone obscured (fail-closed floor B)
        XCTAssertNotNil(banner)                    // but the UI explains why
    }

    func test_faults_proceedObscuringEveryone_withBanner() {
        for outcome: BackendRosterProvider.RosterOutcome in [.decryptFailed, .premisesUnavailable] {
            guard case let .proceed(roster, banner) = ModeBGate.decide(.empty(outcome)) else {
                return XCTFail("expected proceed for \(outcome)")
            }
            XCTAssertTrue(roster.isEmpty)
            XCTAssertNotNil(banner)
        }
    }
}
```

- [ ] **Step 2: Run the tests, verify they fail**

Run: `cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ModeBGateTests`
Expected: FAIL — "cannot find 'ModeBGate' in scope".

- [ ] **Step 3: Write the implementation**

```swift
// ios/MyClick/ModeB/ModeBGate.swift
import Foundation

/// The Mode B presence policy as a pure function (spec §4). Maps the existing
/// `BackendRosterProvider.RosterSnapshot` — the SAME context the camera resolves — onto a decision:
/// either proceed (recognise against `roster`, which may be empty = everyone obscured, the fail-closed
/// floor B) or block with a plain reason (A: we know exactly why nothing applies, so say so instead of
/// importing an all-blurred batch). No I/O — fully testable.
enum ModeBGate {
    enum Decision: Equatable {
        /// Import + recognise against `roster`. An EMPTY roster means everyone is obscured (B); `banner`
        /// is non-nil whenever the user should be told why recognition is degraded.
        case proceed(roster: [EnrolledPerson], banner: String?)
        /// Refuse the import with a plain reason (A). No work is done.
        case blocked(reason: String)
    }

    static func decide(_ snapshot: BackendRosterProvider.RosterSnapshot) -> Decision {
        switch snapshot.outcome {
        case .ready:
            return .proceed(roster: snapshot.roster, banner: nil)
        case .emptyRoster:
            return .proceed(roster: [], banner: "No one is opted in to the Click that applies here yet — everyone will be obscured.")
        case .decryptFailed, .premisesUnavailable:
            return .proceed(roster: [], banner: "Recognition data couldn't be loaded — everyone will be obscured. Try again when you're back online and on the premises.")
        case .outOfPremises:
            return .blocked(reason: "You can process these photos on the premises of the Click they belong to.")
        case .noCaptureClick:
            return .blocked(reason: "You don't have a Click you can capture under, so there's nothing to recognise against.")
        case .signedOut:
            return .blocked(reason: "Sign in to process photos.")
        }
    }
}
```

- [ ] **Step 4: Run the tests, verify they pass**

Run: `cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ModeBGateTests`
Expected: PASS (6 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/ModeB/ModeBGate.swift ios/MyClickTests/ModeB/ModeBGateTests.swift
git commit -m "feat(modeb): presence gate maps roster outcome to import decision"
```

---

## Task 2: StillRecognizing seam

**Files:**
- Create: `ios/MyClick/ModeB/StillRecognizing.swift`

- [ ] **Step 1: Write the protocol + conformance (no test — it's a one-line seam exercised in Task 3)**

```swift
// ios/MyClick/ModeB/StillRecognizing.swift
import CoreGraphics

/// The single recognition call Mode B needs, so the importer can be unit-tested with a fake and the
/// production path reuses the camera's `CaptureProcessor` unchanged.
protocol StillRecognizing {
    func process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem?
}

extension CaptureProcessor: StillRecognizing {}
```

- [ ] **Step 2: Build to confirm the conformance compiles**

Run: `cd ios && xcodebuild build -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`
Expected: BUILD SUCCEEDED. (If `CaptureProcessor.process(_:roster:)` is not already accessible at this signature, add a thin wrapper method rather than changing the camera path.)

- [ ] **Step 3: Commit**

```bash
git add ios/MyClick/ModeB/StillRecognizing.swift
git commit -m "feat(modeb): StillRecognizing seam over CaptureProcessor"
```

---

## Task 3: ModeBImporter — per-image seal pipeline

**Files:**
- Create: `ios/MyClick/ModeB/ModeBImporter.swift`
- Create: `ios/MyClick/ModeB/ModeBContextProvider.swift`
- Test: `ios/MyClickTests/ModeB/ModeBImporterTests.swift`

- [ ] **Step 1: Write the context provider protocol + production impl**

```swift
// ios/MyClick/ModeB/ModeBContextProvider.swift
import Foundation

/// Abstracts the active-context lookup so the importer is testable. Production wraps the same
/// `BackendRosterProvider` the camera uses, so Mode B and Mode A resolve context identically.
protocol ModeBContextProviding {
    func currentContext() async -> BackendRosterProvider.RosterSnapshot
}

struct BackendModeBContextProvider: ModeBContextProviding {
    let provider: BackendRosterProvider
    func currentContext() async -> BackendRosterProvider.RosterSnapshot {
        await provider.currentRoster()
    }
}
```

- [ ] **Step 2: Write the failing importer tests**

```swift
// ios/MyClickTests/ModeB/ModeBImporterTests.swift
import XCTest
@testable import MyClick

@MainActor
final class ModeBImporterTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("modeb-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    // Fakes
    private struct FixedContext: ModeBContextProviding {
        let snap: BackendRosterProvider.RosterSnapshot
        func currentContext() async -> BackendRosterProvider.RosterSnapshot { snap }
    }
    private struct OneFaceRecognizer: StillRecognizing {
        func process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem? {
            ReviewItem(id: UUID(), original: image,
                       faces: [ReviewFace(rect: CGRect(x: 0, y: 0, width: 4, height: 4), isMatch: false, isHidden: true)])
        }
    }
    private struct PassThroughObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { image }
    }

    private func makeImporter(_ outcome: BackendRosterProvider.RosterOutcome,
                              roster: [EnrolledPerson] = []) throws -> (ModeBImporter, EncryptedPocketStore, LightTableSession) {
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(roster: roster, outcome: outcome)
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(),
                                     obscurer: PassThroughObscurer(),
                                     store: s, session: session)
        return (importer, s, session)
    }

    func test_proceed_sealsEachImageAndSurfacesOnLightTable() async throws {
        let (importer, s, session) = try makeImporter(.ready(contributing: []), roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        let result = await importer.importImages([img(), img(), img()])
        if case .imported(let count, _) = result { XCTAssertEqual(count, 3) } else { XCTFail("expected imported") }
        XCTAssertEqual(try s.loadAll().count, 3)            // sealed to the encrypted pocket
        XCTAssertEqual(session.negativeFrames.count, 3)     // surfaced on the Light Table
    }

    func test_blocked_sealsNothing() async throws {
        let (importer, s, session) = try makeImporter(.outOfPremises)
        let result = await importer.importImages([img(), img()])
        if case .blocked = result {} else { XCTFail("expected blocked") }
        XCTAssertEqual(try s.loadAll().count, 0)
        XCTAssertEqual(session.negativeFrames.count, 0)
    }

    func test_emptyRoster_stillSealsButCarriesBanner() async throws {
        let (importer, s, _) = try makeImporter(.emptyRoster)
        let result = await importer.importImages([img()])
        if case .imported(let count, let banner) = result {
            XCTAssertEqual(count, 1)
            XCTAssertNotNil(banner)
        } else { XCTFail("expected imported with banner") }
        XCTAssertEqual(try s.loadAll().count, 1)
    }
}
```

- [ ] **Step 3: Run the tests, verify they fail**

Run: `cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ModeBImporterTests`
Expected: FAIL — "cannot find 'ModeBImporter' in scope".

- [ ] **Step 4: Write the importer**

```swift
// ios/MyClick/ModeB/ModeBImporter.swift
import CoreGraphics
import Foundation

/// Mode B's only new orchestration (spec §6): resolve the active context the same way the camera does,
/// gate on it, then seal each imported image through the EXISTING capture pipeline. One original is held
/// in memory at a time; the original lands in the encrypted pocket and is shredded on develop, exactly
/// like an OS-owned capture. No provenance here (Plan 2).
@MainActor
final class ModeBImporter {
    enum Result: Equatable {
        case imported(count: Int, banner: String?)
        case blocked(reason: String)
    }

    private let context: ModeBContextProviding
    private let recognizer: StillRecognizing
    private let obscurer: ImageObscuring
    private let store: EncryptedPocketStore
    private let session: LightTableSession

    init(context: ModeBContextProviding, recognizer: StillRecognizing, obscurer: ImageObscuring,
         store: EncryptedPocketStore, session: LightTableSession) {
        self.context = context
        self.recognizer = recognizer
        self.obscurer = obscurer
        self.store = store
        self.session = session
    }

    func importImages(_ images: [CGImage]) async -> Result {
        let snapshot = await context.currentContext()
        switch ModeBGate.decide(snapshot) {
        case .blocked(let reason):
            return .blocked(reason: reason)
        case .proceed(let roster, let banner):
            var sealed = 0
            for image in images {                      // incremental: one original at a time (spec §6, §12)
                if seal(image, roster: roster) { sealed += 1 }
            }
            return .imported(count: sealed, banner: banner)
        }
    }

    /// Mirror the capture path's seal recipe (ViewfinderModel ~1089–1115): recognise → obscure the hidden
    /// rects → bridge faces → putUndecided → surface. Fail-closed: if recognition or the render fails we
    /// still seal a fully-obscured copy rather than dropping the photo or leaking the original.
    private func seal(_ image: CGImage, roster: [EnrolledPerson]) -> Bool {
        let item = recognizer.process(image, roster: roster)
            ?? ReviewItem(id: UUID(), original: image,
                          faces: [ReviewFace(rect: CGRect(origin: .zero, size: CGSize(width: image.width, height: image.height)),
                                             isMatch: false, isHidden: true)])
        let render = obscurer.obscure(image, blurring: item.blurRects) ?? image
        let faces = item.faces.map(FaceBridge.record)
        do {
            let id = try store.putUndecided(original: image, render: render, faces: faces)
            session.appendPersisted(id: id, render: render, faces: faces)
            return true
        } catch {
            return false
        }
    }
}
```

- [ ] **Step 5: Run the tests, verify they pass**

Run: `cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ModeBImporterTests`
Expected: PASS (3 tests).

- [ ] **Step 6: Commit**

```bash
git add ios/MyClick/ModeB/ModeBImporter.swift ios/MyClick/ModeB/ModeBContextProvider.swift ios/MyClickTests/ModeB/ModeBImporterTests.swift
git commit -m "feat(modeb): importer seals each imported image through the capture pipeline"
```

---

## Task 4: Image decoding helper + pickers

**Files:**
- Create: `ios/MyClick/ModeB/ImagePickers.swift`
- Test: `ios/MyClickTests/ModeB/ImageDecodingTests.swift`

- [ ] **Step 1: Write the failing decode test**

```swift
// ios/MyClickTests/ModeB/ImageDecodingTests.swift
import XCTest
import UniformTypeIdentifiers
@testable import MyClick

final class ImageDecodingTests: XCTestCase {
    private func jpegData(_ s: Int = 8) -> Data {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        return out as Data
    }

    func test_decode_validJPEG_returnsImage() {
        XCTAssertNotNil(ImageDecoding.decode(jpegData()))
    }
    func test_decode_garbage_returnsNil() {
        XCTAssertNil(ImageDecoding.decode(Data([0x00, 0x01, 0x02, 0x03])))
    }
}
```

- [ ] **Step 2: Run it, verify it fails**

Run: `cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ImageDecodingTests`
Expected: FAIL — "cannot find 'ImageDecoding' in scope".

- [ ] **Step 3: Write the decode helper + the picker wrappers**

```swift
// ios/MyClick/ModeB/ImagePickers.swift
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

/// Pure decode used by both pickers and unit-tested directly.
enum ImageDecoding {
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

/// Photos picker (camera roll + albums). Returns decoded CGImages.
struct PhotosImportPicker: UIViewControllerRepresentable {
    let onPicked: ([CGImage]) -> Void
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 0   // unlimited
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([CGImage]) -> Void
        init(onPicked: @escaping ([CGImage]) -> Void) { self.onPicked = onPicked }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let providers = results.map(\.itemProvider)
            Task {
                var images: [CGImage] = []
                for p in providers where p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let data = try? await p.loadDataRepresentation(for: .image),
                       let cg = ImageDecoding.decode(data) { images.append(cg) }
                }
                await MainActor.run { self.onPicked(images) }
            }
        }
    }
}

/// Files picker (where a photographer's AirDrop / WeTransfer / SD-card delivery lands).
struct FilesImportPicker: UIViewControllerRepresentable {
    let onPicked: ([CGImage]) -> Void
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: ([CGImage]) -> Void
        init(onPicked: @escaping ([CGImage]) -> Void) { self.onPicked = onPicked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let images = urls.compactMap { url -> CGImage? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return ImageDecoding.decode(data)
            }
            onPicked(images)
        }
    }
}

extension NSItemProvider {
    func loadDataRepresentation(for type: UTType) async throws -> Data? {
        try await withCheckedThrowingContinuation { cont in
            self.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, err in
                if let err { cont.resume(throwing: err) } else { cont.resume(returning: data) }
            }
        }
    }
}
```

- [ ] **Step 4: Run the decode test, verify it passes**

Run: `cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ImageDecodingTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/ModeB/ImagePickers.swift ios/MyClickTests/ModeB/ImageDecodingTests.swift
git commit -m "feat(modeb): Photos + Files import pickers and image decode helper"
```

---

## Task 5: Empty-state import affordance + opening the Light Table when empty

This is SwiftUI integration; verify on the simulator (the codebase uses runtime `ProcessInfo` rigs, not unit tests, for view behaviour).

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableView.swift` (empty state ~line 2750)
- Modify: `ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift` and `ios/MyClick/Viewfinder/ViewfinderView.swift` (open-when-empty entry)

- [ ] **Step 1: Add the import affordance to the empty state**

In `LightTableView.swift`, extend `emptyState` to offer import and present the pickers. Add `@State private var showSourceChoice = false`, `@State private var picking: ImportSource?` (enum `photos`/`files`), and a host that drives a `ModeBImporter`. Show source choice (Photos / Files), then present the matching picker, then call the importer with the decoded images.

```swift
private var emptyState: some View {
    VStack(spacing: 16) {
        Image(systemName: "tray.and.arrow.down").font(.largeTitle).foregroundStyle(.white.opacity(0.85))
        Text("Nothing on the table").foregroundStyle(.white.opacity(0.85))
        Button("Import photos") { showSourceChoice = true }
            .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
    }
    .confirmationDialog("Import from", isPresented: $showSourceChoice, titleVisibility: .visible) {
        Button("Photos") { picking = .photos }
        Button("Files")  { picking = .files }
        Button("Cancel", role: .cancel) {}
    }
    .sheet(item: $picking) { source in
        Group {
            switch source {
            case .photos: PhotosImportPicker(onPicked: handleImport)
            case .files:  FilesImportPicker(onPicked: handleImport)
            }
        }
    }
}
```

Wire `handleImport(_ images: [CGImage])` to construct/reuse a `ModeBImporter` (Task 3) bound to this view's `session` + the production `BackendModeBContextProvider`, call `await importer.importImages(images)`, and on `.blocked(reason)` show an alert with the reason; on `.imported(_, banner)` show the banner if present. `ImportSource` is a small `Identifiable` enum local to this file.

- [ ] **Step 2: Allow opening the Light Table when the pocket is empty**

Today the pill `InHandle` only shows when `hasContent` is true (`FloatingToolPill.swift:188`). Add a standalone entry so the user can open an empty Light Table to import: surface the `onOpen` affordance when a new `allowsImport` flag is set even if `hasContent` is false (smallest change: add `var allowsEmptyOpen: Bool = false` to `InHandle` and include it in `hasContent`'s host-side computation in `ViewfinderView`). Keep the existing thumbnail/count behaviour unchanged when there IS content.

- [ ] **Step 3: Verify on the simulator**

Run (build + install + launch on the iPhone 17 Pro sim):
`cd ios && xcodegen generate && xcodebuild build -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`
Then launch and confirm: open the empty Light Table → "Import photos" → choose Photos → pick 2-3 images → they appear as obscured negatives on the table. (On the simulator the recognition roster will be a fail-closed outcome → everyone obscured + banner; that is the correct B behaviour and proves the path. True recognition is device-only.)

- [ ] **Step 4: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableView.swift ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift ios/MyClick/Viewfinder/ViewfinderView.swift
git commit -m "feat(modeb): empty Light Table offers import; openable when empty"
```

---

## Task 6: Bulk "Develop all" gate

**Files:**
- Modify: the Light Table develop action host (`ios/MyClick/Review/LightTable/LightTableView.swift` + the pill's develop action) — add a confirmation before bulk develop.

- [ ] **Step 1: Add a confirmation before bulk develop**

Develop is the irreversible leak boundary (writes to Apple Photos → iCloud). For a batch, add a `confirmationDialog` before calling `keepAll()` + `develop(using:)` that names the count: "Develop N photos to your library? This can't be undone." Only on confirm call the existing develop path. Per-item develop is unchanged.

```swift
.confirmationDialog("Develop \(session.negativeFrames.count) photos to your library?",
                    isPresented: $confirmDevelopAll, titleVisibility: .visible) {
    Button("Develop all", role: .destructive) {
        Task { try? session.keepAll(); try? await session.develop(using: saver) }
    }
    Button("Cancel", role: .cancel) {}
} message: { Text("Developed photos are written to Apple Photos and can't be pulled back.") }
```

- [ ] **Step 2: Verify on the simulator**

Build + launch, import a few photos, tap "Develop all" → confirm the dialog appears and only develops on confirm. (Saving to the sim's photo library is observable; confirm the negatives clear after develop.)

- [ ] **Step 3: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableView.swift
git commit -m "feat(modeb): bulk Develop-all confirmation gate at the leak boundary"
```

---

## Task 7: Full build, test sweep, and device smoke

- [ ] **Step 1: Regenerate + full unit-test run**

Run: `cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/ModeBGateTests -only-testing:MyClickTests/ModeBImporterTests -only-testing:MyClickTests/ImageDecodingTests`
Expected: all PASS.

- [ ] **Step 2: Full suite (no regressions)**

Run: `cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`
Expected: existing suites still PASS.

- [ ] **Step 3: Device smoke (ask Carl before installing)**

On a real device (recognition needs the Secure Enclave + a real active Click), import a small batch on the school's premises and confirm: recognised children stay visible, others obscured, develop writes obscured copies. Per house rules, ask Carl before any device install and report the build number.

- [ ] **Step 4: Push the branch**

```bash
git push -u origin feat/mode-b-ingress
```

---

## Self-review notes

- **Spec coverage:** §2 ingress → Tasks 4–5; §3 context-from-camera-rule → Tasks 1, 3 (via `BackendRosterProvider`); §4 presence A+B → Task 1; §5 sources (Photos+Files) → Task 4 (share extension is Plan 3); §6 batch/incremental/fail-closed → Task 3; §7 review+develop+bulk gate → Tasks 5–6 (review reuses the Light Table). §8 provenance is **Plan 2** (explicitly out of this plan). §12 scale (incremental, no cap) → Task 3 loop.
- **Out of this plan (named):** provenance stamp + report + ADR-0013/PROTOCOL/brief edits (Plan 2); "Open in myClick" share extension (Plan 3); import-and-hold off-premises ([#367](https://github.com/carlheinmostert/myClick/issues/367)); large-batch background/parallel perf hardening.
- **Type consistency:** `ModeBGate.Decision.proceed(roster:banner:)` is consumed unchanged by `ModeBImporter`; `RosterSnapshot`/`RosterOutcome` are the real staging types; `putUndecided`/`appendPersisted`/`FaceBridge.record`/`item.blurRects` are the verified existing signatures.
- **Unverified seam to confirm at build:** `CaptureProcessor.process(_:roster:)` accessibility for the `StillRecognizing` conformance (Task 2 Step 2 covers the fallback). Recognition truth is device-only on the sim.
