# Light Table — Slice 1 (static surface) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Mode A post-shutter review screen with a static, persistent, pocket-backed **Light Table** — film-frame plate over a frosted live viewfinder, 2-axis keep/cut-shred/page gestures, light-switch persistence, and a **Develop** action that prints keepers to Apple Photos.

**Architecture:** A unit-tested core (`LightTableSession` over the existing `EncryptedPocketStore`, plus two new store methods) drives a reworked SwiftUI surface (`LightTableView`) that reuses the existing `ZoomableImageView`/`MarkerAnnotationView` for zoom + face-fix. The in-memory `ReviewQueue` is superseded for this path. No motion/choreography (slice 2) and no protocol change — "Develop" is the store's existing `commit()`.

**Tech Stack:** Swift 5, SwiftUI + UIKit interop, CryptoKit (existing store), XCTest. iOS 17, Xcode 26.5. Unit tests run on the iPhone 17 Pro simulator; the surface is verified by a clean build + an on-device QA checklist.

**Reference:** spec `docs/superpowers/specs/2026-06-09-light-table-static-surface-design.md`; mockup `docs/mockups/light-table-mockup.html`; store `ios/MyClick/Store/Pocket/`.

**Two parts:**
- **Part A — testable core (Tasks 1–7):** strict TDD, complete code, green on the simulator.
- **Part B — the surface + wiring (Tasks 8–13):** structured implementation; each ends with a clean build and a numbered device-QA list. No unit tests are forced onto views.

---

## File Structure

| File | Part | Responsibility |
| --- | --- | --- |
| `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` | A | +`decryptOriginal(_:)` (promote from test-only), +`update(_:render:faces:)` |
| `ios/MyClick/Review/LightTable/LightTableFrame.swift` | A | The view-facing frame value type + `FaceRecord`<->`ReviewFace` bridge |
| `ios/MyClick/Review/LightTable/LightTableSession.swift` | A | `@MainActor ObservableObject` model over the store: load/keep/shred-with-undo/develop/face-fix |
| `ios/MyClickTests/LightTable/*Tests.swift` | A | One test file per testable unit |
| `ios/MyClick/Review/LightTable/NegativeTrimFrame.swift` | B | Black filmstrip rebate + sprockets + frame number (static) |
| `ios/MyClick/Review/LightTable/FrostedViewfinderBackdrop.swift` | B | Composite `displayImage` behind the plate, blurred, edge glow |
| `ios/MyClick/Review/LightTable/LightTableView.swift` | B | The surface: backdrop + plate + trim + paging + 2-axis gestures + light switch + Develop + shred-undo |
| `ios/MyClick/Theme.swift` | B | +`chinagraph` token; remove coral from the review path |
| `ios/MyClick/Viewfinder/ViewfinderView.swift` / `ViewfinderModel.swift` | B | Present `LightTableView`; `putUndecided` on capture; `reconcile` on launch |

The new Light Table code lives under `ios/MyClick/Review/LightTable/` (the source glob `path: MyClick` includes it; run `xcodegen generate` after adding files).

---

## Part A — testable core

### Task 1: `decryptOriginal` (promote from test-only)

**Files:**
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Modify: `ios/MyClickTests/Pocket/EncryptedPocketStoreTests.swift`

- [ ] **Step 1: Update the existing shred test to the real method name**

In `EncryptedPocketStoreTests.swift`, change the one call `store.decryptOriginalForTesting(id)` to `store.decryptOriginal(id)` (test name and assertion unchanged — it still expects a throw after shred).

- [ ] **Step 2: Add a positive test**

Add to `EncryptedPocketStoreTests.swift`:

```swift
func test_decryptOriginal_returnsTheStoredOriginal() throws {
    let store = try makeStore()
    let id = try store.putUndecided(original: solid(20, 90), render: solid(20, 200), faces: [])
    let original = try store.decryptOriginal(id)
    XCTAssertEqual(original.width, 20)
    XCTAssertEqual(original.height, 20)
}
```

- [ ] **Step 3: Run tests to verify the rename fails to compile**

Run: `cd /Users/chm/dev/myClick/.claude/worktrees/<your-worktree>/ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath /tmp/lt-dd -only-testing:MyClickTests/EncryptedPocketStoreTests 2>&1 | tail -30`
Expected: FAIL — "value of type 'EncryptedPocketStore' has no member 'decryptOriginal'".

- [ ] **Step 4: Rename the method to a real API**

In `EncryptedPocketStore.swift`, change the declaration `func decryptOriginalForTesting(_ id: UUID) throws -> CGImage` to:

```swift
    /// Decrypt an item's original on demand (for re-review / manual face-fix).
    func decryptOriginal(_ id: UUID) throws -> CGImage {
        guard let record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        return try ImageCodec.decode(try BlobCrypto.open(try blobs.read(name: record.originalBlob), with: key))
    }
```

- [ ] **Step 5: Run tests to verify green; commit**

Run the Step 3 command. Expected: PASS.
```bash
git add ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/EncryptedPocketStoreTests.swift
git commit -m "feat(store): promote decryptOriginal to a real API for face-fix (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 2: `update(_:render:faces:)`

**Files:**
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`
- Test: `ios/MyClickTests/Pocket/PocketUpdateTests.swift`

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/Pocket/PocketUpdateTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class PocketUpdateTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("upd-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ side: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side)); return ctx.makeImage()!
    }
    private func face() -> FaceRecord {
        FaceRecord(rect: CGRect(x: 1, y: 2, width: 3, height: 4), isMatch: false, isHidden: true,
                   source: "manual", shape: "ellipse")
    }

    func test_update_persistsNewFacesAndRender() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: solid(16), render: solid(16), faces: [])
        try store.update(id, render: solid(24), faces: [face()])
        let item = try store.loadAll().first { $0.id == id }
        XCTAssertEqual(item?.faces.count, 1)
        XCTAssertEqual(item?.faces.first?.source, "manual")
        XCTAssertEqual(item?.render.width, 24)        // the new render is what loads
    }

    func test_update_missingItem_throws() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        XCTAssertThrowsError(try store.update(UUID(), render: solid(8), faces: []))
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `... -only-testing:MyClickTests/PocketUpdateTests`
Expected: FAIL — "no member 'update'".

- [ ] **Step 3: Implement**

Add to `EncryptedPocketStore.swift` (inside the class):

```swift
    /// Replace an item's cached render and face metadata after a manual face-fix.
    /// The original is unchanged; the render is re-encrypted under the same content key.
    func update(_ id: UUID, render: CGImage, faces: [FaceRecord]) throws {
        guard var record = try journal.load().first(where: { $0.id == id }) else {
            throw StoreError.itemNotFound(id)
        }
        let key = try BlobCrypto.unwrap(record.wrappedContentKey, under: storeKey)
        try blobs.write(try BlobCrypto.seal(ImageCodec.encodeJPEG(render), with: key), name: record.renderBlob)
        record.faces = faces
        try journal.upsert(record)
    }
```

- [ ] **Step 4: Run to verify green**

Run the Step 2 command. Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClickTests/Pocket/PocketUpdateTests.swift
git commit -m "feat(store): update(render:faces:) to persist a face-fix (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 3: `LightTableFrame` + face bridge

**Files:**
- Create: `ios/MyClick/Review/LightTable/LightTableFrame.swift`
- Test: `ios/MyClickTests/LightTable/LightTableFrameTests.swift`

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/LightTableFrameTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class LightTableFrameTests: XCTestCase {
    func test_faceBridge_roundTrips() {
        let rf = ReviewFace(rect: CGRect(x: 1, y: 2, width: 3, height: 4),
                            isMatch: true, isHidden: false, source: .manual, shape: .ellipse)
        let record = FaceBridge.record(from: rf)
        XCTAssertEqual(record.source, "manual")
        XCTAssertEqual(record.shape, "ellipse")
        let back = FaceBridge.face(from: record)
        XCTAssertEqual(back.rect, rf.rect)
        XCTAssertEqual(back.isMatch, true)
        XCTAssertEqual(back.source, .manual)
        XCTAssertEqual(back.shape, .ellipse)
    }

    func test_frame_fromPocketItem() {
        // a 1x1 image
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let img = ctx.makeImage()!
        let id = UUID()
        let item = PocketItem(id: id, render: img, state: .stamped,
                              createdAt: Date(timeIntervalSince1970: 0),
                              faces: [FaceRecord(rect: .zero, isMatch: false, isHidden: true,
                                                 source: "detected", shape: "rect")])
        let frame = LightTableFrame(item)
        XCTAssertEqual(frame.id, id)
        XCTAssertTrue(frame.isKept)             // stamped
        XCTAssertEqual(frame.faces.count, 1)
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `... -only-testing:MyClickTests/LightTableFrameTests`
Expected: FAIL — "cannot find 'FaceBridge'/'LightTableFrame' in scope".

- [ ] **Step 3: Implement**

Create `ios/MyClick/Review/LightTable/LightTableFrame.swift`:

```swift
import CoreGraphics

/// A frame as the Light Table surface consumes it: the decrypted render for display
/// plus the metadata needed to inspect / face-fix. The original is fetched on demand.
struct LightTableFrame: Identifiable {
    let id: UUID
    let render: CGImage
    let state: PocketState
    let createdAt: Date
    let faces: [FaceRecord]

    init(_ item: PocketItem) {
        id = item.id; render = item.render; state = item.state
        createdAt = item.createdAt; faces = item.faces
    }

    var isKept: Bool { state == .stamped }
}

/// Bridges the store's string-typed FaceRecord and the UI's enum-typed ReviewFace.
enum FaceBridge {
    static func record(from f: ReviewFace) -> FaceRecord {
        FaceRecord(rect: f.rect, isMatch: f.isMatch, isHidden: f.isHidden,
                   source: f.source == .manual ? "manual" : "detected",
                   shape: f.shape == .ellipse ? "ellipse" : "rect")
    }
    static func face(from r: FaceRecord) -> ReviewFace {
        ReviewFace(rect: r.rect, isMatch: r.isMatch, isHidden: r.isHidden,
                   source: r.source == "manual" ? .manual : .detected,
                   shape: r.shape == "ellipse" ? .ellipse : .rect)
    }
}
```

NOTE: verify the real `ReviewFace` initializer signature at `ios/MyClick/Review/ReviewModel.swift:17`; match its parameter labels exactly. `FaceSource`/`FaceShape` cases are at lines 8/13.

- [ ] **Step 4: Run to verify green**

Run the Step 2 command. Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableFrame.swift ios/MyClickTests/LightTable/LightTableFrameTests.swift
git commit -m "feat(lighttable): frame value type + face bridge (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 4: `LightTableSession.load()`

**Files:**
- Create: `ios/MyClick/Review/LightTable/LightTableSession.swift`
- Test: `ios/MyClickTests/LightTable/LightTableSessionTests.swift`

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/LightTableSessionTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class LightTableSessionTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lts-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    func test_load_populatesVisibleFrames() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        XCTAssertEqual(session.visibleFrames.count, 2)
        XCTAssertEqual(session.keeperCount, 0)
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `... -only-testing:MyClickTests/LightTableSessionTests`
Expected: FAIL — "cannot find 'LightTableSession' in scope".

- [ ] **Step 3: Implement (skeleton + load)**

Create `ios/MyClick/Review/LightTable/LightTableSession.swift`:

```swift
import SwiftUI

/// The Light Table's model: a persistent, pocket-backed session. No camera, no
/// view chrome. Power on/off is view presentation; this owns the frames + decisions.
@MainActor
final class LightTableSession: ObservableObject {
    @Published private(set) var frames: [LightTableFrame] = []
    @Published var currentIndex: Int = 0
    private var pendingShred: Set<UUID> = []
    private let store: EncryptedPocketStore

    init(store: EncryptedPocketStore) { self.store = store }

    /// Frames the surface should show — excludes those mid-undo-window.
    var visibleFrames: [LightTableFrame] { frames.filter { !pendingShred.contains($0.id) } }
    var keeperCount: Int { visibleFrames.filter { $0.isKept }.count }

    func load() throws {
        frames = try store.loadAll().map(LightTableFrame.init)
        clampIndex()
    }

    private func clampIndex() {
        if currentIndex >= visibleFrames.count { currentIndex = max(0, visibleFrames.count - 1) }
    }
}
```

- [ ] **Step 4: Run to verify green**

Run the Step 2 command. Expected: PASS (1 test).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableSession.swift ios/MyClickTests/LightTable/LightTableSessionTests.swift
git commit -m "feat(lighttable): session skeleton + load (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 5: keep / un-keep

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableSession.swift`
- Modify: `ios/MyClickTests/LightTable/LightTableSessionTests.swift`

- [ ] **Step 1: Write the failing test**

Add to `LightTableSessionTests.swift`:

```swift
    func test_keep_thenUnkeep_togglesStateAndCount() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()

        try session.keep(id)
        XCTAssertEqual(session.keeperCount, 1)
        XCTAssertTrue(session.visibleFrames.first { $0.id == id }?.isKept ?? false)

        try session.unkeep(id)
        XCTAssertEqual(session.keeperCount, 0)
    }

    func test_keep_persistsToStore() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load(); try session.keep(id)
        // a fresh session over the same store sees the stamp
        let again = LightTableSession(store: s); try again.load()
        XCTAssertEqual(again.keeperCount, 1)
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `... -only-testing:MyClickTests/LightTableSessionTests`
Expected: FAIL — "no member 'keep'".

- [ ] **Step 3: Implement**

Add to `LightTableSession.swift` (inside the class):

```swift
    func keep(_ id: UUID) throws { try store.stamp(id); try load() }
    func unkeep(_ id: UUID) throws { try store.unstamp(id); try load() }
```

- [ ] **Step 4: Run to verify green**

Run the Step 2 command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableSession.swift ios/MyClickTests/LightTable/LightTableSessionTests.swift
git commit -m "feat(lighttable): keep / un-keep via the store (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 6: cut + shred with an undo window

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableSession.swift`
- Modify: `ios/MyClickTests/LightTable/LightTableSessionTests.swift`

The session models the undo window as state: `requestShred` hides the frame (it leaves `visibleFrames`) but does NOT call the store; `cancelShred` restores it; `confirmShred` makes the crypto-shred permanent. The few-second timer that fires `confirmShred` is the view's job (Task 11).

- [ ] **Step 1: Write the failing test**

Add to `LightTableSessionTests.swift`:

```swift
    func test_requestShred_hidesFrame_butStoreStillHasIt() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s)
        try session.load()
        session.requestShred(id)
        XCTAssertEqual(session.visibleFrames.count, 0)          // hidden from the strip
        XCTAssertEqual(try s.loadAll().count, 1)                // not yet shredded
    }

    func test_cancelShred_restoresFrame() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(id); session.cancelShred(id)
        XCTAssertEqual(session.visibleFrames.count, 1)
    }

    func test_confirmShred_isPermanent() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        session.requestShred(id)
        try session.confirmShred(id)
        XCTAssertEqual(session.visibleFrames.count, 0)
        XCTAssertEqual(try s.loadAll().count, 0)               // crypto-shredded
        XCTAssertThrowsError(try s.decryptOriginal(id))        // unrecoverable
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `... -only-testing:MyClickTests/LightTableSessionTests`
Expected: FAIL — "no member 'requestShred'".

- [ ] **Step 3: Implement**

Add to `LightTableSession.swift` (inside the class):

```swift
    /// Start the undo window: the frame leaves the strip but is not yet shredded.
    func requestShred(_ id: UUID) {
        pendingShred.insert(id)
        objectWillChange.send()
        clampIndex()
    }

    /// Undo: bring the frame back; nothing was destroyed.
    func cancelShred(_ id: UUID) {
        pendingShred.remove(id)
        objectWillChange.send()
    }

    /// The window elapsed: make the crypto-shred permanent.
    func confirmShred(_ id: UUID) throws {
        pendingShred.remove(id)
        try store.shred(id)
        try load()
    }
```

- [ ] **Step 4: Run to verify green**

Run the Step 2 command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableSession.swift ios/MyClickTests/LightTable/LightTableSessionTests.swift
git commit -m "feat(lighttable): cut+shred with an undo window (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 7: Develop + face-fix

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableSession.swift`
- Modify: `ios/MyClickTests/LightTable/LightTableSessionTests.swift`

- [ ] **Step 1: Write the failing test**

Add to `LightTableSessionTests.swift` (the `SpySaver` mirrors the one in `PocketCommitTests`):

```swift
    private final class SpySaver: PhotoSaving {
        var saved = 0
        func save(_ image: CGImage) async throws { saved += 1 }
    }

    func test_develop_printsKeepers_keepsUndecided() async throws {
        let s = try store()
        let keep = try s.putUndecided(original: img(), render: img(), faces: [])
        _ = try s.putUndecided(original: img(), render: img(), faces: [])   // undecided
        let session = LightTableSession(store: s); try session.load()
        try session.keep(keep)

        let saver = SpySaver()
        try await session.develop(using: saver)

        XCTAssertEqual(saver.saved, 1)                       // one keeper printed
        XCTAssertEqual(session.visibleFrames.count, 1)       // undecided remains
        XCTAssertEqual(session.keeperCount, 0)               // developed frame left the table
    }

    func test_applyFaceFix_persistsAndReloads() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(), render: img(), faces: [])
        let session = LightTableSession(store: s); try session.load()
        let fixed = ReviewFace(rect: CGRect(x: 0, y: 0, width: 5, height: 5),
                               isMatch: false, isHidden: true, source: .manual, shape: .ellipse)
        try session.applyFaceFix(id: id, render: img(12), faces: [fixed])
        XCTAssertEqual(session.visibleFrames.first { $0.id == id }?.faces.count, 1)
    }

    func test_decryptOriginal_forFaceFix() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(16), render: img(8), faces: [])
        let session = LightTableSession(store: s); try session.load()
        XCTAssertEqual(try session.original(of: id).width, 16)
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `... -only-testing:MyClickTests/LightTableSessionTests`
Expected: FAIL — "no member 'develop'".

- [ ] **Step 3: Implement**

Add to `LightTableSession.swift` (inside the class):

```swift
    /// Develop: print the grease-penciled keepers to Apple Photos (the store's commit).
    /// Keepers leave the table (originals shredded); undecided frames stay.
    func develop(using saver: PhotoSaving) async throws {
        try await store.commit(using: saver)
        try load()
    }

    /// The original, for entering inspect / face-fix on a persisted frame.
    func original(of id: UUID) throws -> CGImage { try store.decryptOriginal(id) }

    /// Persist a manual face-fix (re-obscured render + corrected faces).
    func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace]) throws {
        try store.update(id, render: render, faces: faces.map(FaceBridge.record))
        try load()
    }
```

- [ ] **Step 4: Run the whole LightTable + store suite green**

Run: `cd .../ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath /tmp/lt-dd -only-testing:MyClickTests/LightTableFrameTests -only-testing:MyClickTests/LightTableSessionTests -only-testing:MyClickTests/PocketUpdateTests -only-testing:MyClickTests/EncryptedPocketStoreTests 2>&1 | grep -E "Test Case.*(passed|failed)|TEST (SUCCEEDED|FAILED)" | tail -40`
Expected: all green.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableSession.swift ios/MyClickTests/LightTable/LightTableSessionTests.swift
git commit -m "feat(lighttable): Develop (commit) + face-fix persistence (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Part B — the surface + wiring

> These tasks build SwiftUI/UIKit views, camera compositing, and gestures. They are verified by a **clean build** and an **on-device QA list**, not unit tests. Each task: implement, `xcodegen generate` if files were added, build for the simulator, commit. The full device-QA list is run once after Task 13 (it needs a real camera + Photos). Provide complete, compiling code; iterate visual detail against the simulator/device.

### Task 8: `NegativeTrimFrame` (static film frame)

**Files:**
- Create: `ios/MyClick/Review/LightTable/NegativeTrimFrame.swift`

- [ ] **Step 1: Implement the view**

Create the view: a container that frames `content` between a top and bottom black rebate (height ~26pt, matching the mockup `--film-edge`), each rebate showing a row of clear sprocket rectangles and a monospaced frame-number label. Use the spec's values; the rebate is `Color(white: 0.05)`, sprockets `Color(white: 0.91)` rounded 2pt. Expose `frameNumber: String` and `positionLabel: String` (e.g. "3B · 07" and "07 / 18"). The whole frame has a 6pt corner radius and clips its content. Parameterize `trimHidden: Bool` — when true, render `content` full-bleed with no rebates (zoom-inspect mode).

```swift
import SwiftUI

struct NegativeTrimFrame<Content: View>: View {
    let frameNumber: String
    let positionLabel: String
    var trimHidden: Bool = false
    @ViewBuilder var content: () -> Content

    private let rebate: CGFloat = 26

    var body: some View {
        if trimHidden {
            content().clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            ZStack {
                content()
                    .padding(.vertical, rebate)
                VStack(spacing: 0) {
                    rebateRow(number: frameNumber, alignTrailing: true)
                    Spacer(minLength: 0)
                    rebateRow(number: positionLabel, alignTrailing: false)
                }
            }
            .background(Color(white: 0.05))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func rebateRow(number: String, alignTrailing: Bool) -> some View {
        HStack(spacing: 9) {
            if alignTrailing { Spacer(minLength: 0) }
            ForEach(0..<6, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.91))
                    .frame(width: 13, height: 10)
            }
            Text(number).font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(white: 0.82))
            if !alignTrailing { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 12)
        .frame(height: rebate)
    }
}
```

- [ ] **Step 2: Build green**

Run: `cd .../ios && xcodegen generate && xcodebuild build -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath /tmp/lt-dd 2>&1 | tail -5`
Expected: `BUILD SUCCEEDED`.

- [ ] **Step 3: Commit**

```bash
git add ios/MyClick/Review/LightTable/NegativeTrimFrame.swift
git commit -m "feat(lighttable): negative-trim film frame (static) (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 9: `FrostedViewfinderBackdrop`

**Files:**
- Create: `ios/MyClick/Review/LightTable/FrostedViewfinderBackdrop.swift`

The app publishes the live frame as `ViewfinderModel.displayImage: CGImage?` (`ios/MyClick/Viewfinder/ViewfinderModel.swift:11`). The backdrop draws that image, blurred, with top/bottom edge glow. It takes the current `CGImage?` as input (the parent observes the model and passes it).

- [ ] **Step 1: Implement**

```swift
import SwiftUI

struct FrostedViewfinderBackdrop: View {
    let frame: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let frame {
                Image(decorative: frame, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 16, opaque: true)
                    .brightness(0.06)
                    .saturation(0.85)
                    .overlay(Color(white: 0.92).opacity(0.18))
            }
            VStack {
                LinearGradient(colors: [Color.white.opacity(0.30), .clear],
                               startPoint: .top, endPoint: .bottom).frame(height: 150)
                Spacer()
                LinearGradient(colors: [.clear, Color.white.opacity(0.30)],
                               startPoint: .top, endPoint: .bottom).frame(height: 150)
            }
        }
        .ignoresSafeArea()
    }
}
```

- [ ] **Step 2: Build green** (same command as Task 8 Step 2). Expected: `BUILD SUCCEEDED`.

- [ ] **Step 3: Commit**

```bash
git add ios/MyClick/Review/LightTable/FrostedViewfinderBackdrop.swift
git commit -m "feat(lighttable): frosted live-viewfinder backdrop (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 10: Theme — chinagraph token, drop coral from the review path

**Files:**
- Modify: `ios/MyClick/Theme.swift`

- [ ] **Step 1: Add the token**

Add to `Theme.swift`:

```swift
extension Color {
    /// Grease-pencil "keep" mark. Authentic chinagraph red wax — NOT coral (#FF6B35).
    static let chinagraph = Color(red: 225/255, green: 29/255, blue: 42/255)   // #E11D2A
}
```

- [ ] **Step 2: Build green**, commit.

```bash
git add ios/MyClick/Theme.swift
git commit -m "feat(lighttable): chinagraph keep-mark token (#153, carries #135)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

NOTE: the old `ReviewView` still references `.brandAccent`; coral is fully removed from this surface when `LightTableView` replaces `ReviewView` (Task 12). Do not delete `brandAccent` yet — the live viewfinder chrome still uses it and that is out of this slice's scope.

---

### Task 11: `LightTableView` — the surface

**Files:**
- Create: `ios/MyClick/Review/LightTable/LightTableView.swift`

This is the heart of the slice. It composes: `FrostedViewfinderBackdrop` (passed the live frame) + the floating plate (a `NegativeTrimFrame` wrapping the current frame's render, or `ZoomableImageView` when inspecting) + a 2-axis drag gesture (vertical: up=requestShred / down=keep-toggle; horizontal: page) + the light-switch control (top-left, dismisses) + a `Develop (N)` control + the shred-undo affordance (a small "shredded — undo" bar with a ~4s timer that calls `session.confirmShred` on expiry or `session.cancelShred` on tap).

- [ ] **Step 1: Implement the surface**

Build `LightTableView` with this structure (complete the bindings against the real `ZoomableImageView` init — see `ios/MyClick/Review/ZoomableImageView.swift` and how `ReviewView` constructs it at `ReviewView.swift:~360`):

```swift
import SwiftUI

struct LightTableView: View {
    @ObservedObject var session: LightTableSession
    let liveFrame: CGImage?                 // ViewfinderModel.displayImage
    let saver: PhotoSaving
    var onPowerOff: () -> Void              // dismiss (table persists)

    @State private var zoomed = false
    @State private var drag: CGSize = .zero
    @State private var pendingUndo: UUID?
    @State private var undoTask: Task<Void, Never>?

    private var current: LightTableFrame? {
        let f = session.visibleFrames
        guard session.currentIndex < f.count else { return nil }
        return f[session.currentIndex]
    }

    var body: some View {
        ZStack {
            FrostedViewfinderBackdrop(frame: liveFrame)

            if let frame = current {
                plate(frame)
                    .frame(width: 320, height: 444)
                    .offset(drag)
                    .gesture(dragGesture)
                    .shadow(color: .black.opacity(0.55), radius: 22, y: 18)
            } else {
                emptyState
            }

            controls
            if let id = pendingUndo { undoBar(id) }
        }
        .onAppear { try? session.load() }
    }

    private func plate(_ frame: LightTableFrame) -> some View {
        NegativeTrimFrame(frameNumber: positionTop(frame),
                          positionLabel: positionBottom(frame),
                          trimHidden: zoomed) {
            // STATIC slice 1: show the cached render. (Inspect/face-fix swaps in
            // ZoomableImageView + MarkerAnnotationView, reused from the old path.)
            Image(decorative: frame.render, scale: 1, orientation: .up)
                .resizable().scaledToFill()
        }
        .overlay(alignment: .center) {
            if frame.isKept { keepStamp }       // static chinagraph mark (draw-on is slice 2)
        }
    }

    private var keepStamp: some View {
        Text("keep")
            .font(.system(size: 17, weight: .heavy))
            .foregroundStyle(Color.chinagraph)
            .rotationEffect(.degrees(-7))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.chinagraph, lineWidth: 3)
                        .padding(-8).rotationEffect(.degrees(-7)))
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { value in
                defer { drag = .zero }
                let dx = value.translation.width, dy = value.translation.height
                if abs(dx) > abs(dy) {
                    if abs(dx) > 60 { page(dx < 0 ? 1 : -1) }
                } else if dy < -60 {
                    startShred()
                } else if dy > 60 {
                    toggleKeep()
                }
            }
    }

    private func page(_ d: Int) {
        let n = session.visibleFrames.count
        session.currentIndex = min(max(0, session.currentIndex + d), max(0, n - 1))
    }
    private func toggleKeep() {
        guard let f = current else { return }
        try? (f.isKept ? session.unkeep(f.id) : session.keep(f.id))
    }
    private func startShred() {
        guard let f = current else { return }
        session.requestShred(f.id)
        pendingUndo = f.id
        undoTask?.cancel()
        let id = f.id
        undoTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, pendingUndo == id {
                try? session.confirmShred(id); pendingUndo = nil
            }
        }
    }

    private func undoBar(_ id: UUID) -> some View {
        VStack { Spacer()
            Button { undoTask?.cancel(); session.cancelShred(id); pendingUndo = nil } label: {
                Label("shredded — undo", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }.padding(.bottom, 90)
        }.foregroundStyle(.white)
    }

    private var controls: some View {
        VStack {
            HStack {
                Button(action: onPowerOff) {              // the light switch (persist)
                    Image(systemName: "power").font(.title3)
                        .padding(10).background(.ultraThinMaterial, in: Circle())
                }
                Spacer()
            }.padding([.top, .leading], 18)
            Spacer()
            Button { Task { try? await session.develop(using: saver) } } label: {
                Text("Develop (\(session.keeperCount))")
                    .font(.headline).foregroundStyle(.black)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(Color.white, in: Capsule())
            }
            .disabled(session.keeperCount == 0)
            .padding(.bottom, 34)
        }.foregroundStyle(.white)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.8))
            Text("Nothing left on the table").foregroundStyle(.white.opacity(0.8))
        }
    }

    private func positionTop(_ f: LightTableFrame) -> String { "3B · \(String(format: "%02d", session.currentIndex + 5))" }
    private func positionBottom(_ f: LightTableFrame) -> String { "\(String(format: "%02d", session.currentIndex + 1)) / \(session.visibleFrames.count)" }
}
```

NOTE: zoom + manual face-fix reuse is wired in this task by swapping the static `Image` for `ZoomableImageView` (binding `zoomed` to its zoom scale, `trimHidden: zoomed`), and routing its marker edits through `session.original(of:)` -> existing obscure -> `session.applyFaceFix(...)`. Match `ZoomableImageView`'s real initializer (read it first); if its API is heavy, keep the static `Image` for fit and present `ZoomableImageView` only once zoomed, to keep this task bounded.

- [ ] **Step 2: Build green** (Task 8 Step 2 command). Fix compile errors against the real `ZoomableImageView`/`ReviewFace` APIs. Expected: `BUILD SUCCEEDED`.

- [ ] **Step 3: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableView.swift
git commit -m "feat(lighttable): the static surface — plate, gestures, develop, shred-undo (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 12: Wire capture, presentation, and launch

**Files:**
- Modify: `ios/MyClick/Viewfinder/ViewfinderModel.swift`
- Modify: `ios/MyClick/Viewfinder/ViewfinderView.swift`

- [ ] **Step 1: Own a store + session on the model**

In `ViewfinderModel.swift`, construct an `EncryptedPocketStore` (directory in Application Support, e.g. `.../pocket`, via `KeychainStoreKeyProvider()`) and a `LightTableSession`. On init, after setup, call `try? store.reconcile()`. In `shutter()` after the obscure pipeline produces the review item, call `try? store.putUndecided(original:, render:, faces: item.faces.map(FaceBridge.record))` (the obscured render is the same image the pipeline already produces for display/save). Keep the existing `reviewQueue.enqueue` only if needed during transition; the target is the session is the source of truth.

Exact insertion points: store/session as `let` properties near `ViewfinderModel.swift:26`; `reconcile()` in `init` near `:57-72`; `putUndecided` at the capture handoff near `:150`.

- [ ] **Step 2: Present `LightTableView` instead of `ReviewView`**

In `ViewfinderView.swift`, replace the review presentation at `:290-292`:

```swift
.fullScreenCover(isPresented: $showReview) {
    LightTableView(session: model.lightTable,
                   liveFrame: model.displayImage,
                   saver: PhotoLibrarySaver(),
                   onPowerOff: { showReview = false })
}
```

The `LightTableView` paints its own opaque frosted backdrop, so the cover needs no transparency. Because `ViewfinderView` observes `model`, the cover content re-evaluates as `model.displayImage` updates, so the backdrop stays live for Mode A. The "N to review" button label becomes the table's frame count (`model.lightTable.visibleFrames.count`).

- [ ] **Step 3: Build green** (Task 8 Step 2 command). Expected: `BUILD SUCCEEDED`.

- [ ] **Step 4: Commit**

```bash
git add ios/MyClick/Viewfinder/ViewfinderModel.swift ios/MyClick/Viewfinder/ViewfinderView.swift
git commit -m "feat(lighttable): wire capture -> pocket, present Light Table, reconcile on launch (#153)" -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 13: Device QA + build-number stamp

**Files:** none (verification).

- [ ] **Step 1: Bump the build number**

Edit `ios/MyClick/BuildInfo.swift` — increment `BuildInfo.number` (decoupled from `CURRENT_PROJECT_VERSION`); note the number to report to Carl (per the device-push rule). Commit.

- [ ] **Step 2: Run the full unit suite green** (Task 7 Step 4 command + the whole pocket suite). Expected: all green.

- [ ] **Step 3: Device QA — numbered list (run on Carl's iPhone CHM after his per-session install OK):**

1. Shoot 3–4 photos; tap "N to review" — the Light Table opens showing a film frame over a frosted live viewfinder.
2. Swipe down on a frame — a chinagraph "keep" mark appears; the Develop count goes up. Swipe down again — it un-keeps.
3. Swipe up on a frame — it leaves the strip and a "shredded — undo" bar appears; tap undo within ~4s — the frame returns.
4. Swipe up and wait out the window — the frame is gone for good.
5. Page left/right — frames move along the strip; the frame number updates.
6. Pinch to zoom — the film trim drops to full-bleed; a missed face can be manually blurred; zoom out — the trim returns and the fix persisted.
7. Tap the power (top-left) — the table closes; reopen — every kept/undecided frame is exactly as left (persistence).
8. Force-quit and relaunch, reopen the table — frames still there (survives restart).
9. Tap **Develop (N)** — kept frames appear in Apple Photos (obscured), leave the table; undecided frames remain.
10. Confirm no coral anywhere on the Light Table; the only accent is the chinagraph keep mark.

---

## Definition of done

- Part A unit suite green on the simulator (Task 7 Step 4).
- Clean build of the app on Xcode 26.5 / iPhone 17 Pro.
- The Light Table replaces the Mode A review screen; capture -> pocket, persistence across restart, keep/shred-with-undo/page, Develop -> Photos, zoom + face-fix, light-switch persistence — all pass the device-QA list.
- No motion/choreography (slice 2), no scrubber/nudge/Reduce-Motion/Mode-B (slice 3).
- Code on `staging` via a `feat/light-table-static` branch -> PR (privacy-adjacent but not crypto; the store contract is unchanged).

## Notes for the executing engineer

- **Read the real APIs before Tasks 3, 11, 12:** `ReviewFace` init (`ReviewModel.swift:17`), `ZoomableImageView` init, `ViewfinderModel` capture handoff (`:150`) and `displayImage` (`:11`), and how `ReviewView` is presented (`ViewfinderView.swift:290`). The plan's code assumes those shapes; match them exactly.
- **`xcodegen generate` after adding any new `.swift` file**, before building (gitignored generated project).
- **Sim is iPhone 17 Pro locally; CI is iPhone 15 Pro / 17.5.** Nothing here is SDK-exotic.
- **No silent fallbacks on load-bearing paths** — but view-layer `try?` is acceptable where a thrown error would only mean "couldn't refresh the strip"; surface store/develop failures to the user (a small banner), don't swallow them.
- **Branch:** ask Carl; suggested `feat/light-table-static`. Target `staging`. The two store-method additions are low-risk; the surface is device-QA gated, so this PR should be validated on Carl's phone before promotion.
- **Do not build slice 2/3 here.** If a motion or polish item tempts you, leave a `// slice 2:` marker and move on.
