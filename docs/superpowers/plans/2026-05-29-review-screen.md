# Review Screen Implementation Plan (Slice 1.5, step B)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Route rigorous-capture output into a private in-app review tray and build the gesture-driven review card stack, so nothing reaches the Photos library until a human saves it.

**Architecture:** The shutter path stops auto-saving. `CaptureProcessor` now returns a `ReviewItem` (the in-memory original + per-face keep/hide decisions) instead of a pre-obscured image; obscuring becomes an on-demand render. A `@MainActor ReviewQueue` holds pending items; `ReviewView` is a swipeable card stack (left=save / up=discard / down=skip / right=undo) with tap-a-face to fix the machine's call. Two next-card advance styles sit behind a `CardAdvanceStyle` seam selected by a one-toggle `AppSettings`.

**Tech Stack:** Swift 5 / SwiftUI, CoreGraphics/CoreImage (existing `FaceObscurer`), Photos (add-only, existing `PhotoLibrarySaver`), XCTest. Repo `/Users/chm/dev/myclick-ios` (XcodeGen; `project.yml` globs `MyClick/`, so new files need `xcodegen generate` before building). Tests: `xcodebuild test` on the iOS simulator.

---

## Context the engineer needs (read before starting)

- **All code work is in `/Users/chm/dev/myclick-ios`** (Swift app), on `main` (solo repo). The docs/specs/tracker repo is a different directory; don't touch it from the code tasks.
- **Spec (your source of truth):** `docs/superpowers/specs/2026-05-29-review-screen-design.md` in the docs repo (`/Users/chm/dev/myClick`).
- **The seam being changed:** today `ViewfinderModel.shutter()` → `CapturePipeline.run()` → `CaptureService.capture()` → `CaptureProcessor.process()` (which obscures) → `PhotoLibrarySaver.save()` writes to Photos. After this plan, the pipeline produces a `ReviewItem` that is enqueued into `ReviewQueue`; obscuring + saving happen only when the user swipes left in `ReviewView`.
- **Existing types you depend on (unchanged):**
  - `ImageObscuring` protocol + `FaceObscurer` — `func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage?` (`MyClick/Recognition/FaceObscurer.swift`). Returns the input unchanged when `boxes` is empty. Boxes are full-res **top-left-origin pixel coords**.
  - `TiledFaceDetector` (`detectFaces(in:) throws -> [FaceBox]`), `RecognitionPipeline` (`embed(face:) throws -> Embedding`, `match(_:against:) -> MatchResult` where `.isMatch: Bool`), `EnrolledPerson`, `FaceBox` (`.rect: CGRect`) — all from `RecognitionKit`.
- **Photos permission is add-only** (`NSPhotoLibraryAddUsageDescription`). Do **not** add fetch/delete of assets — that needs full library access and weakens the privacy posture. This is why undo (Task 6) covers discard/skip only, not save.
- **Build number:** `MyClick/BuildInfo.swift` → `BuildInfo.number`. Currently `10`. Bump it at each device deploy (the on-screen corner tag is the deploy source of truth).
- **Test style:** `MyClickTests/*.swift`, `@testable import MyClick`, build `CGImage` fixtures with `CGContext` (see `MyClickTests/CaptureServiceTests.swift`). Use fakes for protocols (e.g. `FakeSaver: PhotoSaving`).
- **Commit trailer (this repo's convention, from git log + handoff):**
  ```
  Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
  ```
- **Test command (simulator):**
  ```bash
  cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null && \
  xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
    -destination 'platform=iOS Simulator,id=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF' 2>&1 | tail -30
  ```
  (Run `xcodegen generate` after creating/deleting any `MyClick/` source file so the new file is in the project.)

## File structure (what gets created / changed)

New folder `MyClick/Review/`:
- `ReviewModel.swift` — `ReviewFace`, `ReviewItem`, count helpers, `obscuredImage(for:using:)`.
- `ReviewGeometry.swift` — `faceOverlayRect(...)`, `faceIndex(atDisplayPoint:...)` (pure coord transforms for markers + tap hit-testing).
- `SwipeAction.swift` — `SwipeAction` enum + `swipeAction(translation:threshold:)`.
- `AppSettings.swift` — `CardAdvanceStyle` enum + `AppSettings` (UserDefaults-backed, injectable).
- `PhotoLibrarySaver.swift` — `PhotoSaving` + `PhotoLibrarySaver` (moved out of `CaptureService.swift`, unchanged behaviour).
- `ReviewQueue.swift` — `@MainActor ReviewQueue` (enqueue/save/discard/skip/undo/toggleFace).
- `ReviewView.swift` — the card-stack screen.
- `CardAdvance.swift` (Phase 3) — the deck/exposé advance transitions behind the seam.
- `DiscardShatter.swift` (Phase 3) — the discard pixel-shatter view.

Changed:
- `MyClick/Camera/CaptureProcessor.swift` — `process` returns `ReviewItem?`; drops the obscurer dependency.
- `MyClick/Camera/CapturePipeline.swift` — `run` returns `(item: ReviewItem, ms: Int)`; throws on fail-closed.
- `MyClick/Camera/CaptureService.swift` — **deleted** (folded away; saver moved, processing moved to `CapturePipeline`).
- `MyClick/Viewfinder/ViewfinderModel.swift` — owns a `ReviewQueue`; `shutter()` enqueues instead of saving.
- `MyClick/Viewfinder/ViewfinderView.swift` — "N to review" badge + presents `ReviewView`.
- `MyClick/MyClickApp.swift` — owns `AppSettings`; passes queue + settings down.
- `MyClick/BuildInfo.swift` — build number bumps at deploy checkpoints.
- `MyClickTests/CaptureServiceTests.swift` — **deleted**, replaced by `MyClickTests/CaptureProcessorTests.swift`.

---

# Phase 1 — Data & logic (TDD, simulator-tested)

## Task 1: ReviewItem model

**Files:**
- Create: `MyClick/Review/ReviewModel.swift`
- Test: `MyClickTests/ReviewModelTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// MyClickTests/ReviewModelTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

final class ReviewModelTests: XCTestCase {
    private func face(_ x: CGFloat, match: Bool, hidden: Bool) -> ReviewFace {
        ReviewFace(rect: CGRect(x: x, y: 0, width: 10, height: 10), isMatch: match, isHidden: hidden)
    }

    func test_counts_reflectMatchAndHiddenState() {
        let item = ReviewItem(id: UUID(), original: Self.solid(),
            faces: [face(0, match: true, hidden: false),     // yours, kept
                    face(20, match: false, hidden: true),    // stranger, hidden
                    face(40, match: false, hidden: false)])  // stranger, revealed by user
        XCTAssertEqual(item.hiddenCount, 1)
        XCTAssertEqual(item.keptYoursCount, 1)
        XCTAssertEqual(item.blurRects.count, 1)
        XCTAssertEqual(item.blurRects.first?.minX, 20)
    }

    static func solid() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run the test command above. Expected: FAIL (compile error — `ReviewFace`/`ReviewItem` undefined).

- [ ] **Step 3: Write the implementation**

```swift
// MyClick/Review/ReviewModel.swift
import CoreGraphics

/// One detected face in a captured photo: the machine's identity call plus the effective
/// hide/show state (which the user can flip in review). `isHidden` starts as `!isMatch`.
struct ReviewFace: Identifiable {
    let id = UUID()
    let rect: CGRect      // full-res image pixel coords, top-left origin
    let isMatch: Bool     // machine: this face matched an enrolled person
    var isHidden: Bool    // effective: obscure this face when rendering / saving?
}

/// A pending photo awaiting human review. Holds the in-memory original (never written to disk)
/// plus per-face decisions; the obscured image is rendered on demand from these.
struct ReviewItem: Identifiable {
    let id: UUID
    let original: CGImage
    var faces: [ReviewFace]

    /// Faces currently obscured.
    var hiddenCount: Int { faces.filter { $0.isHidden }.count }
    /// Enrolled people kept sharp ("M of yours kept" in the trust chip).
    var keptYoursCount: Int { faces.filter { $0.isMatch && !$0.isHidden }.count }
    /// Rects to blur when rendering the obscured image.
    var blurRects: [CGRect] { faces.filter { $0.isHidden }.map { $0.rect } }
}

/// Render the obscured image for display and for saving. Fail-closed is the obscurer's contract
/// (it blurs exactly the rects passed); an empty set returns the original unchanged.
func obscuredImage(for item: ReviewItem, using obscurer: ImageObscuring) -> CGImage? {
    obscurer.obscure(item.original, blurring: item.blurRects)
}
```

- [ ] **Step 4: Run test to verify it passes**

Run the test command. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/ReviewModel.swift MyClickTests/ReviewModelTests.swift
git commit -m "$(cat <<'EOF'
feat(review): ReviewItem/ReviewFace model + obscured render helper

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Task 2: Review geometry (markers + tap hit-testing)

**Files:**
- Create: `MyClick/Review/ReviewGeometry.swift`
- Test: `MyClickTests/ReviewGeometryTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// MyClickTests/ReviewGeometryTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

final class ReviewGeometryTests: XCTestCase {
    // 100x200 image shown scaledToFit in a 100x100 box -> scale 0.5, drawn 50x100, x-offset 25.
    func test_faceOverlayRect_centersAndScales() {
        let r = faceOverlayRect(faceRect: CGRect(x: 0, y: 0, width: 20, height: 20),
                                imageSize: CGSize(width: 100, height: 200),
                                in: CGSize(width: 100, height: 100))
        XCTAssertEqual(r.minX, 25, accuracy: 0.001)   // letterbox offset
        XCTAssertEqual(r.minY, 0, accuracy: 0.001)
        XCTAssertEqual(r.width, 10, accuracy: 0.001)  // 20 * 0.5
    }

    func test_faceIndex_hitInsideSecondFace() {
        let faces = [ReviewFace(rect: CGRect(x: 0, y: 0, width: 20, height: 20), isMatch: true, isHidden: false),
                     ReviewFace(rect: CGRect(x: 60, y: 0, width: 20, height: 20), isMatch: false, isHidden: true)]
        // point inside the second face's drawn rect (x ~ 25 + 70*0.5 = 60)
        let idx = faceIndex(atDisplayPoint: CGPoint(x: 60, y: 5),
                            imageSize: CGSize(width: 100, height: 200),
                            displaySize: CGSize(width: 100, height: 100), faces: faces)
        XCTAssertEqual(idx, 1)
    }

    func test_faceIndex_missReturnsNil() {
        let faces = [ReviewFace(rect: CGRect(x: 0, y: 0, width: 5, height: 5), isMatch: true, isHidden: false)]
        XCTAssertNil(faceIndex(atDisplayPoint: CGPoint(x: 90, y: 90),
                               imageSize: CGSize(width: 100, height: 200),
                               displaySize: CGSize(width: 100, height: 100), faces: faces))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Expected: FAIL (functions undefined).

- [ ] **Step 3: Write the implementation**

```swift
// MyClick/Review/ReviewGeometry.swift
import CoreGraphics

/// Map a face rect (image pixel coords, top-left origin) to the on-screen rect when the image is
/// shown `scaledToFit` inside `displaySize`. Returns display coords (top-left origin).
func faceOverlayRect(faceRect: CGRect, imageSize: CGSize, in displaySize: CGSize) -> CGRect {
    guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
    let scale = min(displaySize.width / imageSize.width, displaySize.height / imageSize.height)
    let drawnW = imageSize.width * scale, drawnH = imageSize.height * scale
    let offX = (displaySize.width - drawnW) / 2, offY = (displaySize.height - drawnH) / 2
    return CGRect(x: offX + faceRect.minX * scale, y: offY + faceRect.minY * scale,
                  width: faceRect.width * scale, height: faceRect.height * scale)
}

/// Index of the face whose drawn rect contains the tapped display point, or nil. Topmost (last) wins
/// on overlap by iterating in reverse.
func faceIndex(atDisplayPoint p: CGPoint, imageSize: CGSize, displaySize: CGSize, faces: [ReviewFace]) -> Int? {
    for i in faces.indices.reversed() {
        if faceOverlayRect(faceRect: faces[i].rect, imageSize: imageSize, in: displaySize).contains(p) {
            return i
        }
    }
    return nil
}
```

- [ ] **Step 4: Run test to verify it passes** — Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/ReviewGeometry.swift MyClickTests/ReviewGeometryTests.swift
git commit -m "$(cat <<'EOF'
feat(review): face-rect display mapping + tap hit-testing

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Task 3: Swipe action mapping

**Files:**
- Create: `MyClick/Review/SwipeAction.swift`
- Test: `MyClickTests/SwipeActionTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// MyClickTests/SwipeActionTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

final class SwipeActionTests: XCTestCase {
    let t: CGFloat = 80
    func test_left_isSave()     { XCTAssertEqual(swipeAction(translation: CGSize(width: -90, height: 5), threshold: t), .save) }
    func test_right_isUndo()    { XCTAssertEqual(swipeAction(translation: CGSize(width: 90, height: -5), threshold: t), .undo) }
    func test_up_isDiscard()    { XCTAssertEqual(swipeAction(translation: CGSize(width: 5, height: -90), threshold: t), .discard) }
    func test_down_isSkip()     { XCTAssertEqual(swipeAction(translation: CGSize(width: -5, height: 90), threshold: t), .skip) }
    func test_belowThreshold_isNone() { XCTAssertEqual(swipeAction(translation: CGSize(width: -40, height: 10), threshold: t), .none) }
    func test_diagonalDominantAxisWins() {
        // horizontal magnitude wins the tie-break toward save/undo
        XCTAssertEqual(swipeAction(translation: CGSize(width: -100, height: 90), threshold: t), .save)
    }
}
```

- [ ] **Step 2: Run test to verify it fails** — Expected: FAIL.

- [ ] **Step 3: Write the implementation**

```swift
// MyClick/Review/SwipeAction.swift
import CoreGraphics

enum SwipeAction: Equatable { case save, discard, skip, undo, none }

/// Map a drag translation to a committed action once it passes `threshold`. The dominant axis
/// decides (horizontal wins ties): left=save, right=undo, up=discard, down=skip.
func swipeAction(translation t: CGSize, threshold: CGFloat) -> SwipeAction {
    if abs(t.width) >= abs(t.height) {
        if t.width <= -threshold { return .save }
        if t.width >= threshold { return .undo }
    } else {
        if t.height <= -threshold { return .discard }
        if t.height >= threshold { return .skip }
    }
    return .none
}
```

- [ ] **Step 4: Run test to verify it passes** — Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/SwipeAction.swift MyClickTests/SwipeActionTests.swift
git commit -m "$(cat <<'EOF'
feat(review): drag-translation to swipe-action mapping

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Task 4: AppSettings + CardAdvanceStyle

**Files:**
- Create: `MyClick/Review/AppSettings.swift`
- Test: `MyClickTests/AppSettingsTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// MyClickTests/AppSettingsTests.swift
import XCTest
@testable import MyClick

final class AppSettingsTests: XCTestCase {
    private func suite() -> UserDefaults {
        let d = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        return d
    }

    func test_defaultsToDeck() {
        XCTAssertEqual(AppSettings(defaults: suite()).cardAdvanceStyle, .deck)
    }

    func test_persistsAcrossInstances() {
        let d = suite()
        let a = AppSettings(defaults: d)
        a.cardAdvanceStyle = .expose
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.cardAdvanceStyle, .expose)
    }
}
```

- [ ] **Step 2: Run test to verify it fails** — Expected: FAIL.

- [ ] **Step 3: Write the implementation**

```swift
// MyClick/Review/AppSettings.swift
import SwiftUI

/// How the next card arrives in review. Evaluation toggle for now; graduates to a real user
/// setting only if both styles are loved on device (see spec §7).
enum CardAdvanceStyle: String, CaseIterable, Identifiable {
    case deck, expose
    var id: String { rawValue }
    var label: String { self == .deck ? "Deck" : "Exposé" }
}

/// App-level settings. One toggle today; UserDefaults-backed and injectable for tests.
final class AppSettings: ObservableObject {
    private let defaults: UserDefaults
    private static let advanceKey = "cardAdvanceStyle"

    @Published var cardAdvanceStyle: CardAdvanceStyle {
        didSet { defaults.set(cardAdvanceStyle.rawValue, forKey: Self.advanceKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let raw = defaults.string(forKey: Self.advanceKey) ?? CardAdvanceStyle.deck.rawValue
        self.cardAdvanceStyle = CardAdvanceStyle(rawValue: raw) ?? .deck
    }
}
```

- [ ] **Step 4: Run test to verify it passes** — Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/AppSettings.swift MyClickTests/AppSettingsTests.swift
git commit -m "$(cat <<'EOF'
feat(review): AppSettings + CardAdvanceStyle (deck/expose) toggle

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Task 5: Reroute the capture path (no more auto-save)

This refactors the shutter pipeline to produce a `ReviewItem` and removes the auto-save. It moves `PhotoSaving`/`PhotoLibrarySaver` to their own file (the saver now belongs to the tray), deletes `CaptureService`, and updates `CaptureProcessor` + `CapturePipeline`. Existing `CaptureServiceTests` is replaced by `CaptureProcessorTests`.

**Files:**
- Create: `MyClick/Review/PhotoLibrarySaver.swift`
- Modify: `MyClick/Camera/CaptureProcessor.swift`
- Modify: `MyClick/Camera/CapturePipeline.swift`
- Delete: `MyClick/Camera/CaptureService.swift`
- Delete: `MyClickTests/CaptureServiceTests.swift`
- Create: `MyClickTests/CaptureProcessorTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// MyClickTests/CaptureProcessorTests.swift
import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

private struct NoFacePipeline: RecognitionPipeline {
    func detectFaces(in image: CGImage) -> [FaceBox] { [] }
    func embed(face: CGImage) throws -> Embedding { Embedding(values: Array(repeating: 0, count: 512)) }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}

final class CaptureProcessorTests: XCTestCase {
    private func solid() -> CGImage {
        let ctx = CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 200,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        return ctx.makeImage()!
    }

    func test_returnsReviewItem_holdingOriginal() {
        let proc = CaptureProcessor(detector: TiledFaceDetector(), pipeline: NoFacePipeline())
        let img = solid()
        let item = proc.process(img, roster: [])
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.original.width, 50)   // original retained, not pre-obscured
        XCTAssertEqual(item?.faces.count, 0)        // no faces in a solid image
    }
}
```

- [ ] **Step 2: Delete the obsolete test and run to verify failure**

```bash
cd /Users/chm/dev/myclick-ios && rm MyClickTests/CaptureServiceTests.swift && xcodegen generate >/dev/null
```
Run the test command. Expected: FAIL (`CaptureProcessor.process` still returns `CaptureResult?`; `process(_:roster:)` signature mismatch; `CaptureProcessor(detector:pipeline:)` initialiser doesn't exist yet).

- [ ] **Step 3: Move the saver to its own file**

Create `MyClick/Review/PhotoLibrarySaver.swift` with the saver moved verbatim from `CaptureService.swift`:

```swift
// MyClick/Review/PhotoLibrarySaver.swift
import Photos
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

protocol PhotoSaving {
    func save(_ image: CGImage) async throws
}

/// Writes a CGImage to the Photos library as a JPEG. Used for the obscured output only.
/// Add-only Photos access: this creates assets but never reads or deletes them.
struct PhotoLibrarySaver: PhotoSaving {
    struct SaveError: Error {}
    func save(_ image: CGImage) async throws {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { throw SaveError() }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw SaveError() }
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: data as Data, options: nil)
        }
    }
}
```

- [ ] **Step 4: Rewrite `CaptureProcessor` to return a `ReviewItem`**

Replace the entire contents of `MyClick/Camera/CaptureProcessor.swift`:

```swift
// MyClick/Camera/CaptureProcessor.swift
import CoreGraphics
import RecognitionKit

/// The rigorous, NON-real-time shutter pipeline: thorough tiled detection -> embed -> match.
/// Produces a ReviewItem (original + per-face keep/hide decisions); obscuring is deferred to the
/// review tray's render step. Fail-closed: detection failure returns nil (nothing enters the tray);
/// a face that can't be embedded is marked hidden.
struct CaptureProcessor {
    let detector: TiledFaceDetector
    let pipeline: RecognitionPipeline

    func process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem? {
        let faces: [FaceBox]
        do { faces = try detector.detectFaces(in: image) }
        catch { return nil }   // detection failed -> fail closed, nothing to review

        var reviewFaces: [ReviewFace] = []
        for f in faces {
            let matched: Bool
            if let crop = image.cropping(to: f.rect), let embedding = try? pipeline.embed(face: crop) {
                matched = pipeline.match(embedding, against: roster).isMatch
            } else {
                matched = false   // fail-closed: couldn't decide -> hide
            }
            reviewFaces.append(ReviewFace(rect: f.rect, isMatch: matched, isHidden: !matched))
        }
        return ReviewItem(id: UUID(), original: image, faces: reviewFaces)
    }
}
```

- [ ] **Step 5: Rewrite `CapturePipeline` to return the item + timing and delete `CaptureService`**

Replace the entire contents of `MyClick/Camera/CapturePipeline.swift`:

```swift
// MyClick/Camera/CapturePipeline.swift
import CoreGraphics
import RecognitionKit
import os

/// Serialises rigorous capture processing so the recognition pipeline is never run concurrently
/// with itself. Produces a ReviewItem for the tray (no saving here). Logs per-capture timing.
actor CapturePipeline {
    struct ProcessingFailed: Error {}
    private let processor: CaptureProcessor
    private let log = Logger(subsystem: "camera.myclick", category: "capture")

    init(processor: CaptureProcessor) { self.processor = processor }

    /// Process one capture into a review item. Returns the item and processing duration in ms.
    /// Throws ProcessingFailed (fail-closed) if no item could be produced.
    func run(original: CGImage, roster: [EnrolledPerson]) throws -> (item: ReviewItem, ms: Int) {
        let start = DispatchTime.now()
        guard let item = processor.process(original, roster: roster) else { throw ProcessingFailed() }
        let ms = Int(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
        log.log("capture processed: \(item.faces.count) faces in \(ms) ms")
        return (item, ms)
    }
}
```

Then delete the now-empty service file:
```bash
cd /Users/chm/dev/myclick-ios && rm MyClick/Camera/CaptureService.swift
```

> Note: `CaptureService.ProcessingFailed` was referenced in `ViewfinderModel.captureFullRes()`. Task 7 updates that call site. Until Task 7, the build will not link — that is expected; Task 5's verification is the compile of the changed files via the test run, which Task 7 completes. To keep Task 5 independently green, also apply the minimal `ViewfinderModel` change in Step 6 below.

- [ ] **Step 6: Patch `ViewfinderModel` so the project compiles (minimal; full wiring in Task 7)**

In `MyClick/Viewfinder/ViewfinderModel.swift`:

Replace the capture-pipeline construction (currently building `CaptureService(...)` with a saver):
```swift
self.capturePipeline = CapturePipeline(service: CaptureService(
    processor: CaptureProcessor(detector: TiledFaceDetector(), pipeline: pipeline, obscurer: obscurer),
    saver: PhotoLibrarySaver()))
```
with:
```swift
self.capturePipeline = CapturePipeline(
    processor: CaptureProcessor(detector: TiledFaceDetector(), pipeline: pipeline))
```

Replace the body of `shutter()`'s success branch (the `capturePipeline.run` call) so it compiles against the new return type — temporarily drop the result on the floor (Task 7 enqueues it):
```swift
do {
    let (_, ms) = try await self.capturePipeline.run(original: original, roster: roster)
    await MainActor.run { self.processingCount -= 1; self.lastCaptureMs = ms }
} catch {
    await MainActor.run {
        self.processingCount -= 1
        self.lastError = "Couldn't make a safe photo - nothing was saved."
    }
}
```

Replace the throw in `captureFullRes()`:
```swift
else { cont.resume(throwing: CaptureService.ProcessingFailed()) }
```
with:
```swift
else { cont.resume(throwing: CapturePipeline.ProcessingFailed()) }
```

- [ ] **Step 7: Run tests to verify they pass**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null && \
xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,id=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF' 2>&1 | tail -30
```
Expected: BUILD SUCCEEDED; all tests PASS (the obscuring is no longer auto-applied at capture; `FaceObscurerTests`, `FrameProcessorTests` unaffected — the live path is untouched).

- [ ] **Step 8: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add MyClick/Review/PhotoLibrarySaver.swift MyClick/Camera/CaptureProcessor.swift \
        MyClick/Camera/CapturePipeline.swift MyClick/Viewfinder/ViewfinderModel.swift \
        MyClickTests/CaptureProcessorTests.swift
git add -u MyClick/Camera/CaptureService.swift MyClickTests/CaptureServiceTests.swift
git commit -m "$(cat <<'EOF'
refactor(capture): shutter produces a ReviewItem instead of auto-saving

CaptureProcessor now returns the in-memory original + per-face decisions;
obscuring/saving deferred to the review tray. Saver moved to Review/.
CaptureService folded into CapturePipeline.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Task 6: ReviewQueue (the private tray)

**Files:**
- Create: `MyClick/Review/ReviewQueue.swift`
- Test: `MyClickTests/ReviewQueueTests.swift`

Undo covers **discard** and **skip** only. Undo of a save is intentionally not supported in v1 — the obscured photo is already safely in Photos, and deleting it would require full (read/write) Photos access, which the app deliberately avoids (add-only). A save clears the undo buffer. (Flagged in the spec follow-ups.)

- [ ] **Step 1: Write the failing test**

```swift
// MyClickTests/ReviewQueueTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

private final class FakeSaver: PhotoSaving {
    var saved: [CGImage] = []
    func save(_ image: CGImage) async throws { saved.append(image) }
}
private struct PassThroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { image }
}

@MainActor
final class ReviewQueueTests: XCTestCase {
    private func solid() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }
    private func item() -> ReviewItem {
        ReviewItem(id: UUID(), original: solid(),
                   faces: [ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2), isMatch: false, isHidden: true)])
    }

    func test_enqueue_increasesCount() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item()); q.enqueue(item())
        XCTAssertEqual(q.count, 2)
        XCTAssertNotNil(q.current)
    }

    func test_save_writesObscuredAndRemovesFront() async {
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        q.enqueue(item())
        await q.save()
        XCTAssertEqual(saver.saved.count, 1)
        XCTAssertEqual(q.count, 0)
    }

    func test_discard_removesWithoutSaving_andUndoRestores() async {
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        let it = item(); q.enqueue(it)
        q.discard()
        XCTAssertEqual(q.count, 0)
        XCTAssertEqual(saver.saved.count, 0)
        await q.undo()
        XCTAssertEqual(q.count, 1)
        XCTAssertEqual(q.current?.id, it.id)
    }

    func test_skip_movesToBack() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); q.enqueue(a); q.enqueue(b)
        q.skip()
        XCTAssertEqual(q.current?.id, b.id)   // a went to the back
        XCTAssertEqual(q.count, 2)
    }

    func test_toggleFace_flipsHiddenOnFront() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        XCTAssertEqual(q.current?.hiddenCount, 1)
        q.toggleFace(0)
        XCTAssertEqual(q.current?.hiddenCount, 0)
    }

    func test_undoAfterSave_isNoop() async {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        await q.save()
        await q.undo()
        XCTAssertEqual(q.count, 0)   // save is not undoable in v1
    }
}
```

- [ ] **Step 2: Run test to verify it fails** — Expected: FAIL (`ReviewQueue` undefined).

- [ ] **Step 3: Write the implementation**

```swift
// MyClick/Review/ReviewQueue.swift
import SwiftUI
import CoreGraphics

/// The private in-app review tray. Holds pending items in memory (never to disk). The front item
/// is the current card. Save renders the obscured image and writes it to Photos; discard destroys;
/// skip rotates to the back; undo restores the last discarded/skipped card (not saves).
@MainActor
final class ReviewQueue: ObservableObject {
    @Published private(set) var items: [ReviewItem] = []

    private let obscurer: ImageObscuring
    private let saver: PhotoSaving

    private enum Disposition { case discarded, skipped }
    private var lastDispatched: (item: ReviewItem, disposition: Disposition)?

    init(obscurer: ImageObscuring, saver: PhotoSaving) {
        self.obscurer = obscurer
        self.saver = saver
    }

    var current: ReviewItem? { items.first }
    var count: Int { items.count }

    func enqueue(_ item: ReviewItem) { items.append(item) }

    /// Obscured render of an item (for display and save). Nil if rendering fails.
    func obscured(_ item: ReviewItem) -> CGImage? { obscuredImage(for: item, using: obscurer) }

    /// Flip a face's hide/show state on the front card (tap-to-fix).
    func toggleFace(_ index: Int) {
        guard !items.isEmpty, items[0].faces.indices.contains(index) else { return }
        items[0].faces[index].isHidden.toggle()
    }

    /// Render the obscured image and write it to Photos, then drop the front item. Fail-closed:
    /// if rendering fails, nothing is saved and the item stays in the tray. Saves are not undoable.
    func save() async {
        guard let item = items.first, let out = obscured(item) else { return }
        do {
            try await saver.save(out)
            items.removeFirst()
            lastDispatched = nil
        } catch {
            // leave the item in the tray; the screen surfaces the error
        }
    }

    /// Destroy the front item; nothing is written.
    func discard() {
        guard !items.isEmpty else { return }
        let item = items.removeFirst()
        lastDispatched = (item, .discarded)
    }

    /// Move the front item to the back (decide later).
    func skip() {
        guard !items.isEmpty else { return }
        let item = items.removeFirst()
        items.append(item)
        lastDispatched = (item, .skipped)
    }

    /// Restore the last discarded/skipped card to the front. No-op after a save.
    func undo() async {
        guard let last = lastDispatched else { return }
        switch last.disposition {
        case .discarded:
            items.insert(last.item, at: 0)
        case .skipped:
            if let idx = items.firstIndex(where: { $0.id == last.item.id }) {
                let it = items.remove(at: idx); items.insert(it, at: 0)
            } else {
                items.insert(last.item, at: 0)
            }
        }
        lastDispatched = nil
    }
}
```

- [ ] **Step 4: Run test to verify it passes** — Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/ReviewQueue.swift MyClickTests/ReviewQueueTests.swift
git commit -m "$(cat <<'EOF'
feat(review): ReviewQueue tray (enqueue/save/discard/skip/undo/toggle)

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

# Phase 2 — UI shell + wiring (build, device-verified)

UI tasks are build-verified on the simulator and feel-verified on device. No new XCTest assertions for SwiftUI views; each task ends with a clean build, and Phase 2 ends with a device checkpoint.

## Task 7: Wire the tray into the app + viewfinder entry point

**Files:**
- Modify: `MyClick/Viewfinder/ViewfinderModel.swift`
- Modify: `MyClick/Viewfinder/ViewfinderView.swift`
- Modify: `MyClick/MyClickApp.swift`

- [ ] **Step 1: Give `ViewfinderModel` a `ReviewQueue` and enqueue on shutter**

In `MyClick/Viewfinder/ViewfinderModel.swift`:

Add a stored property near the other lets:
```swift
let reviewQueue: ReviewQueue
```

In `init`, after building `obscurer`, construct the queue (reuse the same obscurer instance):
```swift
self.reviewQueue = ReviewQueue(obscurer: obscurer, saver: PhotoLibrarySaver())
```

In `shutter()`, change the success branch to enqueue the item (it currently drops `_`):
```swift
do {
    let (item, ms) = try await self.capturePipeline.run(original: original, roster: roster)
    await MainActor.run {
        self.processingCount -= 1
        self.lastCaptureMs = ms
        self.reviewQueue.enqueue(item)
    }
} catch {
    await MainActor.run {
        self.processingCount -= 1
        self.lastError = "Couldn't make a safe photo - nothing was saved."
    }
}
```

- [ ] **Step 2: Add the "N to review" badge + presentation to `ViewfinderView`**

In `MyClick/Viewfinder/ViewfinderView.swift`, observe the queue and present the review screen. Add stored properties:
```swift
@ObservedObject var queue: ReviewQueue
@ObservedObject var settings: AppSettings
@State private var showReview = false
```

Add the badge as an overlay (top-trailing, below the build tag area) — insert a new overlay modifier:
```swift
.overlay(alignment: .top) {
    if queue.count > 0 {
        Button {
            showReview = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "tray.full.fill")
                Text("\(queue.count) to review")
            }
            .font(.subheadline.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.blue, in: Capsule())
        }
        .padding(.top, 8)
    }
}
.fullScreenCover(isPresented: $showReview) {
    ReviewView(queue: queue, settings: settings)
}
```

- [ ] **Step 3: Pass the queue + settings from the app root**

In `MyClick/MyClickApp.swift`, own `AppSettings` and pass both down:
```swift
@StateObject private var viewfinder = ViewfinderModel()
@StateObject private var settings = AppSettings()
```
and update the `ViewfinderView` construction:
```swift
ViewfinderView(model: viewfinder, queue: viewfinder.reviewQueue, settings: settings)
```

- [ ] **Step 4: Build (ReviewView doesn't exist yet — stop here is expected to fail)**

> `ReviewView` is created in Task 8. To keep Task 7 self-contained, add a temporary minimal `ReviewView` stub now and replace it in Task 8, OR sequence Task 8 immediately after and build once. Recommended: add the stub so Task 7 compiles:

```swift
// MyClick/Review/ReviewView.swift  (temporary stub, replaced in Task 8)
import SwiftUI
struct ReviewView: View {
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack { Text("\(queue.count) to review"); Button("Close") { dismiss() } }
    }
}
```

Build:
```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null && \
xcodebuild build -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,id=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF' 2>&1 | tail -20
```
Expected: BUILD SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Viewfinder/ViewfinderModel.swift MyClick/Viewfinder/ViewfinderView.swift \
        MyClick/MyClickApp.swift MyClick/Review/ReviewView.swift
git commit -m "$(cat <<'EOF'
feat(review): wire ReviewQueue into shutter + viewfinder "N to review" entry

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Task 8: ReviewView — the card stack

Replaces the Task 7 stub with the real review card: full-bleed obscured photo, face markers, trust chip, batch counter, exit, the drag gesture (live destination cue + threshold commit), and tap-to-fix. Basic transitions only — the dramatic animations and advance styles come in Phase 3.

**Files:**
- Modify: `MyClick/Review/ReviewView.swift`

- [ ] **Step 1: Write the full ReviewView**

```swift
// MyClick/Review/ReviewView.swift
import SwiftUI
import CoreGraphics

struct ReviewView: View {
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var drag: CGSize = .zero
    private let threshold: CGFloat = 90   // tune on device

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let item = queue.current {
                card(for: item)
            } else {
                emptyState
            }
            header
        }
    }

    // MARK: header (counter + exit)
    private var header: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.title3.bold()).foregroundStyle(.white)
                        .padding(10).background(.black.opacity(0.4), in: Circle())
                }
                Spacer()
                if queue.count > 0 {
                    Text("\(queue.count) to review").font(.subheadline).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.4), in: Capsule())
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            Spacer()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.green)
            Text("All reviewed").foregroundStyle(.white)
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
        }
    }

    // MARK: the card
    private func card(for item: ReviewItem) -> some View {
        GeometryReader { geo in
            let display = geo.size
            let obscured = queue.obscured(item)
            ZStack {
                if let obscured {
                    Image(decorative: obscured, scale: 1, orientation: .up)
                        .resizable().scaledToFit()
                        .frame(width: display.width, height: display.height)
                }
                // face markers
                ForEach(Array(item.faces.enumerated()), id: \.element.id) { _, face in
                    let r = faceOverlayRect(faceRect: face.rect,
                                            imageSize: CGSize(width: item.original.width, height: item.original.height),
                                            in: display)
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(face.isHidden ? Color.white.opacity(0.7) : Color.green, lineWidth: 2)
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                }
                trustChip(item).position(x: 90, y: 70)
                dragCue
            }
            .contentShape(Rectangle())
            .offset(drag)
            .rotationEffect(.degrees(Double(drag.width / 20)))
            .gesture(dragGesture(imageSize: CGSize(width: item.original.width, height: item.original.height),
                                 display: display))
            .onTapGesture { location in
                handleTap(location, imageSize: CGSize(width: item.original.width, height: item.original.height),
                          display: display)
            }
        }
    }

    private func trustChip(_ item: ReviewItem) -> some View {
        Text("\(item.hiddenCount) hidden · \(item.keptYoursCount) of yours kept")
            .font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.5), in: Capsule())
    }

    // MARK: live destination cue while dragging
    private var dragCue: some View {
        let action = swipeAction(translation: drag, threshold: threshold)
        return Group {
            switch action {
            case .save:    cueLabel("SAVE", .green, .leading)
            case .discard: cueLabel("DISCARD", .red, .top)
            case .skip:    cueLabel("SKIP", .gray, .bottom)
            case .undo:    cueLabel("UNDO", .blue, .trailing)
            case .none:    EmptyView()
            }
        }
    }
    private func cueLabel(_ text: String, _ color: Color, _ edge: Alignment) -> some View {
        Text(text).font(.title.bold()).foregroundStyle(color)
            .padding(12).background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge)
            .padding(24)
    }

    // MARK: gestures
    private func dragGesture(imageSize: CGSize, display: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { value in
                let action = swipeAction(translation: value.translation, threshold: threshold)
                commit(action)
            }
    }

    private func commit(_ action: SwipeAction) {
        switch action {
        case .save:    Task { await queue.save(); resetDrag() }
        case .discard: queue.discard(); resetDrag()
        case .skip:    queue.skip(); resetDrag()
        case .undo:    Task { await queue.undo(); resetDrag() }
        case .none:    withAnimation(.spring()) { drag = .zero }
        }
    }
    private func resetDrag() { withAnimation(.spring(duration: 0.25)) { drag = .zero } }

    private func handleTap(_ location: CGPoint, imageSize: CGSize, display: CGSize) {
        if let idx = faceIndex(atDisplayPoint: location, imageSize: imageSize, displaySize: display,
                               faces: queue.current?.faces ?? []) {
            queue.toggleFace(idx)
        }
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null && \
xcodebuild build -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,id=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF' 2>&1 | tail -20
```
Expected: BUILD SUCCEEDED.

- [ ] **Step 3: Run the full test suite (no regressions)**

```bash
cd /Users/chm/dev/myclick-ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,id=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF' 2>&1 | tail -20
```
Expected: all tests PASS.

- [ ] **Step 4: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/ReviewView.swift
git commit -m "$(cat <<'EOF'
feat(review): card-stack ReviewView (drag triage, trust chip, tap-to-fix)

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Checkpoint A — device build (core flow)

> **Ask Carl for install permission first** (convention: never install without asking). Bump `BuildInfo.number` to **11** in `MyClick/BuildInfo.swift`, commit (`chore: build 11 (review tray + card stack)`), then build + deploy Release per the handoff's device commands. Tell Carl the build number to confirm in the on-screen corner tag.

Device test list (scoped to this change):
1. Take 3 photos quickly — camera stays responsive; the "N to review" badge counts up.
2. The badge shows the right count; tapping it opens the review screen.
3. Swipe **left** on a card → it saves; only then does the photo appear in Apple Photos.
4. Swipe **up** → discard; that photo never appears in Photos.
5. Swipe **down** → skip; the card goes to the back, the next appears.
6. Swipe **right** right after a discard → the discarded card comes back.
7. **Tap a blurred face** → it reveals (green ring); tap a kept face → it hides; the trust-chip counts update; saving writes the toggled version.
8. Exit mid-review → un-swiped shots remain in the tray (badge still shows them).
9. Kill the app with shots un-reviewed → they're gone (expected; in-memory tray).
10. Confirm: no unobscured original ever appears in Photos.

---

# Phase 3 — Animations & advance styles (device-tuned)

Both tasks here are feel decisions; timings/parameters are tuned on device. Each ends with a build; the phase ends with a device checkpoint.

## Task 9: CardAdvanceStyle seam — Deck + Exposé

**Files:**
- Create: `MyClick/Review/CardAdvance.swift`
- Modify: `MyClick/Review/ReviewView.swift`

- [ ] **Step 1: Implement both advance styles behind one seam**

```swift
// MyClick/Review/CardAdvance.swift
import SwiftUI

/// Renders the card stack for a given advance style. The front card is provided by the caller as
/// `content`; this owns how upcoming cards are presented behind/around it and the advance motion.
struct CardStackBackground: View {
    let style: CardAdvanceStyle
    let upcoming: [ReviewItem]          // items behind the front (queue.items.dropFirst())
    let render: (ReviewItem) -> Image?  // obscured thumbnail renderer

    var body: some View {
        switch style {
        case .deck:   deck
        case .expose: expose
        }
    }

    // Deck: a couple of receding, dimmed cards behind the focus card.
    private var deck: some View {
        ZStack {
            ForEach(Array(upcoming.prefix(2).enumerated().reversed()), id: \.element.id) { i, item in
                let depth = CGFloat(i + 1)
                RoundedRectangle(cornerRadius: 16)
                    .fill(.white.opacity(0.06))
                    .overlay { render(item)?.resizable().scaledToFit().opacity(0.25) }
                    .scaleEffect(1 - depth * 0.04)
                    .offset(y: depth * 14)
            }
        }
    }

    // Exposé: a horizontal strip of upcoming thumbnails above the focus card.
    private var expose: some View {
        VStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(upcoming.prefix(8)) { item in
                        render(item)?.resizable().scaledToFill()
                            .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                            .opacity(0.7)
                    }
                }.padding(.horizontal, 16)
            }
            .frame(height: 64)
            Spacer()
        }
        .padding(.top, 56)
    }
}
```

- [ ] **Step 2: Mount the background behind the card + add the toggle**

In `MyClick/Review/ReviewView.swift`, insert the stack background behind the current card (inside the top-level `ZStack`, before `card(for:)`):
```swift
if queue.count > 0 {
    CardStackBackground(
        style: settings.cardAdvanceStyle,
        upcoming: Array(queue.items.dropFirst()),
        render: { item in queue.obscured(item).map { Image(decorative: $0, scale: 1, orientation: .up) } }
    )
}
```

Add a small evaluation toggle to `header` (right of the counter):
```swift
Picker("", selection: $settings.cardAdvanceStyle) {
    ForEach(CardAdvanceStyle.allCases) { Text($0.label).tag($0) }
}
.pickerStyle(.segmented).frame(width: 160)
```

- [ ] **Step 3: Build to verify it compiles**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null && \
xcodebuild build -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,id=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF' 2>&1 | tail -20
```
Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/CardAdvance.swift MyClick/Review/ReviewView.swift
git commit -m "$(cat <<'EOF'
feat(review): Deck + Expose advance styles behind CardAdvanceStyle toggle

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Task 10: Decision animations (discard shatter / save pulse / skip tuck)

**Files:**
- Create: `MyClick/Review/DiscardShatter.swift`
- Modify: `MyClick/Review/ReviewView.swift`

Timings target ~350ms, non-blocking (spec §6). The discard pixel-shatter is the brand promise as motion; a restrained fallback (red wash + shrink) is kept in reserve and toggleable in code.

- [ ] **Step 1: Build the discard shatter overlay**

```swift
// MyClick/Review/DiscardShatter.swift
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// The dramatic discard animation: the photo pixelates, a red glow blooms, and the mosaic tiles
/// burst apart and fade — the photo being anonymised and destroyed. ~350ms, tune on device.
struct DiscardShatter: View {
    let image: CGImage
    let onComplete: () -> Void

    @State private var progress: CGFloat = 0   // 0 -> 1 over the animation
    private let tiles = 8                       // grid resolution of the burst, tune on device

    var body: some View {
        GeometryReader { geo in
            let pix = pixelated(image, scale: 6 + progress * 30)   // grows chunkier as it dies
            ZStack {
                if let pix {
                    ForEach(0..<(tiles * tiles), id: \.self) { idx in
                        tile(idx, image: pix, in: geo.size)
                    }
                }
            }
            .overlay(Color.red.opacity(0.35 * sin(progress * .pi)))   // red glow blooms then fades
        }
        .onAppear {
            withAnimation(.easeIn(duration: 0.35)) { progress = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { onComplete() }
        }
        .allowsHitTesting(false)
    }

    private func tile(_ idx: Int, image: CGImage, in size: CGSize) -> some View {
        let col = idx % tiles, row = idx / tiles
        let tw = size.width / CGFloat(tiles), th = size.height / CGFloat(tiles)
        // each tile drifts outward from centre and fades
        let dx = (CGFloat(col) - CGFloat(tiles - 1) / 2) * progress * 26
        let dy = (CGFloat(row) - CGFloat(tiles - 1) / 2) * progress * 26
        return Image(decorative: image, scale: 1, orientation: .up)
            .resizable().scaledToFill()
            .frame(width: size.width, height: size.height)
            .mask(Rectangle().frame(width: tw, height: th)
                .position(x: tw * (CGFloat(col) + 0.5), y: th * (CGFloat(row) + 0.5)))
            .offset(x: dx, y: dy)
            .opacity(1 - progress)
    }

    private func pixelated(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let ci = CIImage(cgImage: image)
        let f = CIFilter.pixellate(); f.inputImage = ci; f.scale = Float(scale)
        f.center = CGPoint(x: ci.extent.midX, y: ci.extent.midY)
        guard let out = f.outputImage else { return nil }
        return CIContext().createCGImage(out, from: ci.extent)
    }
}
```

- [ ] **Step 2: Wire the three animations into `ReviewView`**

In `ReviewView`, add transient animation state and drive it from `commit(_:)`:
```swift
@State private var shatterImage: CGImage?     // non-nil while the discard animation plays
@State private var savePulse = false          // brief green pulse on save
```

Change `commit(.discard)` and `commit(.save)`:
```swift
case .discard:
    if let item = queue.current, let img = queue.obscured(item) {
        shatterImage = img
        queue.discard()      // remove from the model immediately; the overlay plays over the gap
    }
    resetDrag()
case .save:
    Task {
        withAnimation(.easeOut(duration: 0.25)) { savePulse = true }
        await queue.save()
        withAnimation { savePulse = false }
        resetDrag()
    }
```

Skip keeps the quiet default (just `resetDrag()` with the existing spring — the "dip-and-tuck").

Overlay the shatter + save pulse in the top-level `ZStack` (after `header`):
```swift
if let img = shatterImage {
    DiscardShatter(image: img) { shatterImage = nil }
        .ignoresSafeArea()
}
if savePulse {
    Color.green.opacity(0.25).ignoresSafeArea()
        .overlay(Image(systemName: "checkmark.circle.fill").font(.system(size: 80)).foregroundStyle(.green))
        .transition(.opacity)
}
```

> Restrained discard fallback (kept in reserve): instead of `DiscardShatter`, animate the card with `.scaleEffect` to 0 + a red overlay over 0.25s. Leave a `// FALLBACK:` comment in `commit(.discard)` documenting the swap so it's one edit to switch on device if the shatter underperforms.

- [ ] **Step 3: Build to verify it compiles**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null && \
xcodebuild build -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,id=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF' 2>&1 | tail -20
```
Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
cd /Users/chm/dev/myclick-ios && xcodegen generate >/dev/null
git add MyClick/Review/DiscardShatter.swift MyClick/Review/ReviewView.swift
git commit -m "$(cat <<'EOF'
feat(review): discard pixel-shatter, save pulse, quiet skip animations

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

## Checkpoint B — device build (feel)

> Ask Carl for install permission. Bump `BuildInfo.number` to **12**, commit (`chore: build 12 (review animations + advance styles)`), build + deploy Release, tell Carl the number.

Device tuning list:
1. Discard shatter — does the pixel-burst read as "destroyed"? Tune `tiles`, drift distance, duration; or switch to the restrained fallback.
2. Save — does the green pulse + tick feel like a reward? Tune timing; consider the "dock into Photos" motion if the flat pulse feels weak.
3. Skip — is it quiet enough (no fanfare)?
4. Deck vs Exposé — flip the toggle; which sustains better over a 10-shot cull? Decide whether to keep both (graduate to a real setting) or cut one.
5. Drag `threshold` (90) — too twitchy / too stiff? Tune.
6. Tap-to-fix hit target — are faces easy to hit? If small faces are fiddly, add the thumbnail-strip fallback (spec §5) as a follow-up.
7. Obscured re-render latency on toggle — acceptable, or downscale the display render?

---

## Self-review (completed during planning)

- **Spec coverage:** Flow B private tray (Tasks 5–7), card with markers + trust chip + counter + exit (Task 8), gestures left/up/down/right (Tasks 3, 8), tap-to-fix (Tasks 2, 6, 8), animations (Task 10), both advance styles behind a toggle (Tasks 4, 9), architecture pieces `ReviewQueue`/`ReviewView`/`CardAdvanceStyle`/CaptureProcessor change/tray entry (Tasks 4–9), privacy: in-memory original never to disk + zeroed on leave (Tasks 1, 5, 6 — items hold `CGImage` in memory only; removing from `items` drops the last reference). **Save-undo is intentionally out (privacy: add-only Photos access) — flag for Carl.**
- **Type consistency:** `ReviewItem`/`ReviewFace` field names (`rect`, `isMatch`, `isHidden`), `swipeAction(translation:threshold:)`, `faceOverlayRect(faceRect:imageSize:in:)`, `faceIndex(atDisplayPoint:imageSize:displaySize:faces:)`, `ReviewQueue` methods, `CaptureProcessor(detector:pipeline:)`, `CapturePipeline(processor:)` `.run -> (item:ms:)` are used consistently across tasks.
- **Open follow-ups (not blockers):** thumbnail-strip tap fallback; tray encrypted persistence across app kill; save-undo decision; possible downscaled display render.
