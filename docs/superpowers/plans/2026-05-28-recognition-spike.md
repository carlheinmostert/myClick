# Slice 1 — Recognition Spike Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a keepable on-device iOS app that enrols 2-3 consenting adults, then in a live camera viewfinder keeps enrolled faces sharp and blurs every stranger, and on shutter saves only the obscured photo to Apple Photos (original in memory only).

**Architecture:** A new dedicated iOS app repo. The recognition core (detect/embed/match) lives in a local Swift package `RecognitionKit` behind a `RecognitionPipeline` protocol — the future shared-library seam, lifted from homefit's MobileFaceNet pipeline. The `MyClick` app target owns the camera, enrolment, a plaintext local store, the CoreImage obscuring, and the SwiftUI viewfinder + shutter. A single `FrameProcessor` trunk (detect -> embed -> match -> collect blur boxes -> obscure) is shared by the live and shutter paths.

**Tech Stack:** Swift 5.9+, SwiftUI, iOS 17+ (iPhone 12+/A14), AVFoundation, Vision, CoreML (MobileFaceNet), CoreImage, Accelerate, Photos. SwiftPM for the package. No third-party SDKs.

**Source spec:** [`docs/superpowers/specs/2026-05-28-recognition-spike-design.md`](../specs/2026-05-28-recognition-spike-design.md) (in the `myClick` docs repo).

**Reuse source (homefit, read-only):** `/Users/chm/dev/TrainMe/tools/safe-mode-v2-bench/Sources/SafeModeBench/` — `MobileFaceNet.mlmodel`, `MobileFaceNetEmbedder.swift`.

---

## Conventions for every task

- **Repo path:** all code paths below are relative to the new repo root `/Users/chm/dev/myclick-ios/`.
- **Branch:** confirm the branch name with Carl before Task 2's first code commit (his convention; assume `feat/recognition-spike` unless told otherwise). Task 1 scaffolding lands on `main` of the new repo.
- **No emojis** in code, comments, or commit messages.
- **Comments:** only where the WHY is non-obvious (e.g. Vision vs CoreImage coordinate-origin differences). No narration comments.
- **Package tests** (`RecognitionKit`) run on the Mac via `swift test` (the package builds for macOS too — see Task 1). **App-target tests** run on an iOS simulator via the xcodebuild MCP. **Camera/UI** is verified on a physical iPhone 12+ (the acceptance gate) — simulators have no camera or Neural Engine.
- **Test fixtures:** Tasks 3, 4, and 6 need real face images: two distinct consenting-adult faces (`personA_1.jpg`, `personA_2.jpg`, `personB_1.jpg`) plus one no-face image (`noface.jpg`). These live at `RecognitionKit/Tests/RecognitionKitTests/Fixtures/` but are **gitignored — never committed** (biometric data must not enter git history; the repo goes public). The fixture-dependent tests must call `XCTSkipUnless`/throw `XCTSkip` when an image is absent so a fresh clone's `swift test` stays green; when the images are present locally they run real assertions. Carl drops the images; do not fabricate them.

---

## Task 1: Scaffold the repo, app, and RecognitionKit package

**Files:**
- Create: `/Users/chm/dev/myclick-ios/` (new git repo)
- Create: `MyClick.xcodeproj` (SwiftUI app, iOS 17 min, bundle id `camera.myclick.ios`)
- Create: `RecognitionKit/Package.swift`
- Create: `RecognitionKit/Sources/RecognitionKit/RecognitionKit.swift` (placeholder)
- Create: `RecognitionKit/Sources/RecognitionKit/Resources/MobileFaceNet.mlmodel` (copied from homefit)
- Create: `RecognitionKit/Tests/RecognitionKitTests/SmokeTests.swift`
- Create: `.gitignore` (Swift/Xcode)

- [ ] **Step 1: Create the repo directory and Xcode app**

Use the xcodebuild MCP `scaffold_ios_project` (or Xcode) to create a SwiftUI app named `MyClick` at `/Users/chm/dev/myclick-ios/`, iOS deployment target 17.0, bundle identifier `camera.myclick.ios`, interface SwiftUI, language Swift. Then:

```bash
cd /Users/chm/dev/myclick-ios && git init
```

- [ ] **Step 2: Add a Swift .gitignore**

Create `/Users/chm/dev/myclick-ios/.gitignore`:

```gitignore
.DS_Store
xcuserdata/
*.xcuserstate
DerivedData/
.build/
.swiftpm/
build/
```

- [ ] **Step 3: Create the RecognitionKit local package**

Create `RecognitionKit/Package.swift` (macOS platform is included so the pure pipeline can be unit-tested with `swift test`, no simulator needed):

```swift
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RecognitionKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "RecognitionKit", targets: ["RecognitionKit"])
    ],
    targets: [
        .target(
            name: "RecognitionKit",
            resources: [.process("Resources/MobileFaceNet.mlmodel")]
        ),
        .testTarget(
            name: "RecognitionKitTests",
            dependencies: ["RecognitionKit"],
            resources: [.process("Fixtures")]
        )
    ]
)
```

Create the placeholder `RecognitionKit/Sources/RecognitionKit/RecognitionKit.swift`:

```swift
public enum RecognitionKit {
    public static let version = 1
}
```

Create an empty fixtures dir so the test target builds: `RecognitionKit/Tests/RecognitionKitTests/Fixtures/.gitkeep`.

- [ ] **Step 4: Copy the model into the package**

```bash
cp /Users/chm/dev/TrainMe/tools/safe-mode-v2-bench/Sources/SafeModeBench/MobileFaceNet.mlmodel \
   /Users/chm/dev/myclick-ios/RecognitionKit/Sources/RecognitionKit/Resources/MobileFaceNet.mlmodel
```

- [ ] **Step 5: Add the package as a local dependency of the app**

In `MyClick.xcodeproj`, add `RecognitionKit` as a local Swift package dependency and link the `RecognitionKit` library to the `MyClick` app target. (xcodebuild MCP or Xcode UI.)

- [ ] **Step 6: Smoke test the package builds and tests run**

Create `RecognitionKit/Tests/RecognitionKitTests/SmokeTests.swift`:

```swift
import XCTest
@testable import RecognitionKit

final class SmokeTests: XCTestCase {
    func test_packageVersion() {
        XCTAssertEqual(RecognitionKit.version, 1)
    }
}
```

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test`
Expected: PASS (1 test).

- [ ] **Step 7: Verify the app builds for the simulator**

Use the xcodebuild MCP: set session defaults (project `MyClick.xcodeproj`, scheme `MyClick`, an available iPhone 15/16 simulator) and `build_sim`.
Expected: BUILD SUCCEEDED.

- [ ] **Step 8: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add -A
git commit -m "chore: scaffold MyClick iOS app + RecognitionKit package with MobileFaceNet model"
```

---

## Task 2: RecognitionKit core types

**Files:**
- Create: `RecognitionKit/Sources/RecognitionKit/Embedding.swift`
- Create: `RecognitionKit/Sources/RecognitionKit/FaceBox.swift`
- Create: `RecognitionKit/Sources/RecognitionKit/EnrolledPerson.swift`
- Create: `RecognitionKit/Sources/RecognitionKit/MatchResult.swift`
- Test: `RecognitionKit/Tests/RecognitionKitTests/EmbeddingTests.swift`

- [ ] **Step 1: Write the failing test**

`RecognitionKit/Tests/RecognitionKitTests/EmbeddingTests.swift`:

```swift
import XCTest
import Foundation
@testable import RecognitionKit

final class EmbeddingTests: XCTestCase {
    func test_blobRoundTrip_preservesValues() {
        let raw = (0..<512).map { Float($0 % 7) - 3 }
        let e = Embedding(values: raw)
        let restored = Embedding(blob: e.blob)
        XCTAssertEqual(restored.values.count, 512)
        // After defensive L2 re-normalisation, the unit-norm vectors match.
        for i in 0..<512 {
            XCTAssertEqual(restored.values[i], e.values[i], accuracy: 1e-5)
        }
    }

    func test_isUnitNorm_afterInit() {
        let e = Embedding(values: (0..<512).map { _ in Float.random(in: -1...1) })
        let norm = sqrt(e.values.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-4)
    }

    func test_cosineSimilarity_ofIdenticalVectors_isOne() {
        let e = Embedding(values: (0..<512).map { _ in Float.random(in: -1...1) })
        XCTAssertEqual(e.cosineSimilarity(to: e), 1.0, accuracy: 1e-4)
    }

    func test_blob_is2048Bytes() {
        let e = Embedding(values: (0..<512).map { _ in 1 })
        XCTAssertEqual(e.blob.count, 2048)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter EmbeddingTests`
Expected: FAIL ("cannot find 'Embedding' in scope").

- [ ] **Step 3: Implement the types**

`RecognitionKit/Sources/RecognitionKit/Embedding.swift`:

```swift
import Foundation
import Accelerate

/// A 512-dimensional, L2-normalised face embedding.
/// The backing wire form is the 2048-byte (512 x Float32 little-endian) blob the model emits.
public struct Embedding: Equatable, Sendable {
    public static let dimension = 512
    public static let byteLength = dimension * 4

    public let values: [Float]   // length 512, unit L2 norm

    public init(values: [Float]) {
        precondition(values.count == Embedding.dimension, "embedding must be 512-d")
        self.values = Embedding.l2normalised(values)
    }

    public init(blob: Data) {
        precondition(blob.count == Embedding.byteLength, "blob must be 2048 bytes")
        var floats = [Float](repeating: 0, count: Embedding.dimension)
        _ = floats.withUnsafeMutableBytes { blob.copyBytes(to: $0) }
        self.init(values: floats)
    }

    public var blob: Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Cosine similarity == dot product because both vectors are unit-norm.
    public func cosineSimilarity(to other: Embedding) -> Double {
        var dot: Float = 0
        vDSP_dotpr(values, 1, other.values, 1, &dot, vDSP_Length(Embedding.dimension))
        return Double(dot)
    }

    private static func l2normalised(_ v: [Float]) -> [Float] {
        var norm: Float = 0
        vDSP_svesq(v, 1, &norm, vDSP_Length(v.count))
        norm = sqrt(norm)
        guard norm > 0 else { return v }
        var out = [Float](repeating: 0, count: v.count)
        var divisor = norm
        vDSP_vsdiv(v, 1, &divisor, &out, 1, vDSP_Length(v.count))
        return out
    }
}
```

`RecognitionKit/Sources/RecognitionKit/FaceBox.swift`:

```swift
import CoreGraphics

/// One detected face, in the source image's pixel coordinates with a top-left origin.
public struct FaceBox: Equatable, Sendable {
    public let rect: CGRect
    public init(rect: CGRect) { self.rect = rect }
}
```

`RecognitionKit/Sources/RecognitionKit/EnrolledPerson.swift`:

```swift
import Foundation

/// A person enrolled locally, with their multi-angle templates.
public struct EnrolledPerson: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var templates: [Embedding]

    public init(id: UUID = UUID(), name: String, templates: [Embedding]) {
        self.id = id
        self.name = name
        self.templates = templates
    }
}

extension Embedding: Codable {
    private enum CodingKeys: String, CodingKey { case values }
}
```

`RecognitionKit/Sources/RecognitionKit/MatchResult.swift`:

```swift
/// The outcome of matching one embedding against the roster.
public struct MatchResult: Equatable, Sendable {
    public let person: EnrolledPerson?  // nil => no match => treat as stranger
    public let similarity: Double       // best cosine similarity considered
    public let isMatch: Bool
    public init(person: EnrolledPerson?, similarity: Double, isMatch: Bool) {
        self.person = person
        self.similarity = similarity
        self.isMatch = isMatch
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter EmbeddingTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add RecognitionKit/Sources/RecognitionKit RecognitionKit/Tests/RecognitionKitTests/EmbeddingTests.swift
git commit -m "feat: RecognitionKit core types (Embedding, FaceBox, EnrolledPerson, MatchResult)"
```

---

## Task 3: Embedder — lift homefit's MobileFaceNet and wrap to RecognitionKit

**Files:**
- Create: `RecognitionKit/Sources/RecognitionKit/MobileFaceNetEmbedder.swift` (copied from homefit, minimal edits)
- Create: `RecognitionKit/Sources/RecognitionKit/FaceEmbedder.swift` (thin wrapper -> `Embedding`)
- Add fixtures: `RecognitionKit/Tests/RecognitionKitTests/Fixtures/personA_1.jpg`, `personA_2.jpg`, `personB_1.jpg`
- Test: `RecognitionKit/Tests/RecognitionKitTests/EmbedderTests.swift`

- [ ] **Step 1: Copy the homefit embedder verbatim, then make two edits**

```bash
cp /Users/chm/dev/TrainMe/tools/safe-mode-v2-bench/Sources/SafeModeBench/MobileFaceNetEmbedder.swift \
   /Users/chm/dev/myclick-ios/RecognitionKit/Sources/RecognitionKit/MobileFaceNetEmbedder.swift
```

Edits to the copied file:
1. Confirm `Bundle.module` resolves `MobileFaceNet` (the homefit copy already loads `Bundle.module.url(forResource: "MobileFaceNet", ...)`; since we added the model to this package's resources in Task 1, no change needed — but verify the resource name is exactly `MobileFaceNet`).
2. Change the dispatch-queue label string from `studio.homefit.mobilefacenet.embedder.bench` to `camera.myclick.recognitionkit.embedder`.

Leave the contract untouched: `func embed(face: CGImage) throws -> Data`, `static let embeddingDimension = 512`, `static func cosineSimilarity(_:_:) -> Double`, input `(1,3,112,112)` NCHW RGB normalised `(px-127.5)/128`, output 512-float L2-normalised.

- [ ] **Step 2: Add the fixture images**

Add two distinct consenting-adult faces (>=2 crops of person A, >=1 of person B) as the fixtures listed above. These must be real faces for a meaningful test. If unavailable, STOP and ask Carl.

- [ ] **Step 3: Write the failing test**

`RecognitionKit/Tests/RecognitionKitTests/EmbedderTests.swift`:

```swift
import XCTest
import CoreGraphics
import ImageIO
@testable import RecognitionKit

final class EmbedderTests: XCTestCase {
    private func loadFixture(_ name: String) throws -> CGImage {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "jpg"))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    func test_embed_producesUnitNorm512() throws {
        let img = try loadFixture("personA_1")
        let e = try FaceEmbedder().embed(face: img)
        XCTAssertEqual(e.values.count, 512)
        let norm = sqrt(e.values.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-3)
    }

    func test_samePerson_scoresHigherThanDifferentPerson() throws {
        let embedder = FaceEmbedder()
        let a1 = try embedder.embed(face: loadFixture("personA_1"))
        let a2 = try embedder.embed(face: loadFixture("personA_2"))
        let b1 = try embedder.embed(face: loadFixture("personB_1"))
        let same = a1.cosineSimilarity(to: a2)
        let diff = a1.cosineSimilarity(to: b1)
        XCTAssertGreaterThan(same, diff)
    }

    func test_embed_isDeterministic() throws {
        let embedder = FaceEmbedder()
        let img = try loadFixture("personA_1")
        let e1 = try embedder.embed(face: img)
        let e2 = try embedder.embed(face: img)
        XCTAssertEqual(e1.cosineSimilarity(to: e2), 1.0, accuracy: 1e-4)
    }
}
```

- [ ] **Step 4: Run test to verify it fails**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter EmbedderTests`
Expected: FAIL ("cannot find 'FaceEmbedder' in scope").

- [ ] **Step 5: Implement the wrapper**

`RecognitionKit/Sources/RecognitionKit/FaceEmbedder.swift`:

```swift
import CoreGraphics

/// Adapts the lifted MobileFaceNetEmbedder (Data out) to RecognitionKit's Embedding type.
public struct FaceEmbedder {
    private let core: MobileFaceNetEmbedder
    public init(core: MobileFaceNetEmbedder = .shared) { self.core = core }

    public func embed(face: CGImage) throws -> Embedding {
        Embedding(blob: try core.embed(face: face))
    }
}
```

- [ ] **Step 6: Run test to verify it passes**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter EmbedderTests`
Expected: PASS (3 tests). If `same` is not clearly above `diff`, the fixtures are too similar/poor — get better crops, don't loosen the test.

- [ ] **Step 7: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add RecognitionKit/Sources/RecognitionKit/MobileFaceNetEmbedder.swift \
        RecognitionKit/Sources/RecognitionKit/FaceEmbedder.swift \
        RecognitionKit/Tests/RecognitionKitTests/EmbedderTests.swift \
        RecognitionKit/Tests/RecognitionKitTests/Fixtures
git commit -m "feat: MobileFaceNet embedder lifted from homefit + FaceEmbedder wrapper"
```

---

## Task 4: Face detection

**Files:**
- Create: `RecognitionKit/Sources/RecognitionKit/FaceDetector.swift`
- Test: `RecognitionKit/Tests/RecognitionKitTests/FaceDetectorTests.swift`
- Add fixture: `RecognitionKit/Tests/RecognitionKitTests/Fixtures/noface.jpg`

- [ ] **Step 1: Write the failing test**

`RecognitionKit/Tests/RecognitionKitTests/FaceDetectorTests.swift`:

```swift
import XCTest
import CoreGraphics
import ImageIO
@testable import RecognitionKit

final class FaceDetectorTests: XCTestCase {
    private func loadFixture(_ name: String) throws -> CGImage {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "jpg"))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    func test_detectsOneFace_inSingleFaceImage() throws {
        let boxes = FaceDetector().detectFaces(in: try loadFixture("personA_1"))
        XCTAssertEqual(boxes.count, 1)
    }

    func test_returnsEmpty_forNoFaceImage() throws {
        let boxes = FaceDetector().detectFaces(in: try loadFixture("noface"))
        XCTAssertTrue(boxes.isEmpty)
    }

    func test_boxesAreWithinImageBounds() throws {
        let img = try loadFixture("personA_1")
        let bounds = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        for b in FaceDetector().detectFaces(in: img) {
            XCTAssertTrue(bounds.contains(b.rect), "\(b.rect) escapes \(bounds)")
        }
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter FaceDetectorTests`
Expected: FAIL ("cannot find 'FaceDetector' in scope").

- [ ] **Step 3: Implement the detector**

`RecognitionKit/Sources/RecognitionKit/FaceDetector.swift`:

```swift
import Vision
import CoreGraphics

public struct FaceDetector {
    public init() {}

    public func detectFaces(in image: CGImage) -> [FaceBox] {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []  // fail-closed: no boxes rather than a wrong frame; caller decides
        }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return (request.results ?? []).map { obs in
            // Vision boundingBox is normalised [0,1] with a bottom-left origin;
            // FaceBox uses image-pixel coordinates with a top-left origin.
            let bb = obs.boundingBox
            let rect = CGRect(x: bb.minX * w,
                              y: (1 - bb.maxY) * h,
                              width: bb.width * w,
                              height: bb.height * h)
            return FaceBox(rect: rect.integral.intersection(CGRect(x: 0, y: 0, width: w, height: h)))
        }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter FaceDetectorTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add RecognitionKit/Sources/RecognitionKit/FaceDetector.swift \
        RecognitionKit/Tests/RecognitionKitTests/FaceDetectorTests.swift \
        RecognitionKit/Tests/RecognitionKitTests/Fixtures/noface.jpg
git commit -m "feat: Vision face detection -> FaceBox (top-left pixel coords)"
```

---

## Task 5: Matcher

**Files:**
- Create: `RecognitionKit/Sources/RecognitionKit/Matcher.swift`
- Test: `RecognitionKit/Tests/RecognitionKitTests/MatcherTests.swift`

- [ ] **Step 1: Write the failing test** (synthetic embeddings, no model needed)

`RecognitionKit/Tests/RecognitionKitTests/MatcherTests.swift`:

```swift
import XCTest
@testable import RecognitionKit

final class MatcherTests: XCTestCase {
    private func emb(_ seed: Float) -> Embedding {
        Embedding(values: (0..<512).map { sin(Float($0) * 0.01 + seed) })
    }

    func test_matchesNearestPersonAboveThreshold() {
        let probe = emb(0.0)
        let near = EnrolledPerson(name: "A", templates: [emb(0.0001)])
        let far = EnrolledPerson(name: "B", templates: [emb(5.0)])
        let r = Matcher(threshold: 0.5).match(probe, against: [far, near])
        XCTAssertTrue(r.isMatch)
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertGreaterThanOrEqual(r.similarity, 0.5)
    }

    func test_belowThreshold_returnsStranger() {
        let probe = emb(0.0)
        let only = EnrolledPerson(name: "A", templates: [emb(5.0)])
        let r = Matcher(threshold: 0.99).match(probe, against: [only])
        XCTAssertFalse(r.isMatch)
        XCTAssertNil(r.person)
    }

    func test_emptyRoster_returnsStranger() {
        let r = Matcher(threshold: 0.5).match(emb(0.0), against: [])
        XCTAssertFalse(r.isMatch)
        XCTAssertNil(r.person)
    }

    func test_usesMaxOverTemplates() {
        // A's best template is a near-perfect match even though another is far.
        let probe = emb(0.0)
        let a = EnrolledPerson(name: "A", templates: [emb(9.0), emb(0.0001)])
        let r = Matcher(threshold: 0.9).match(probe, against: [a])
        XCTAssertTrue(r.isMatch)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter MatcherTests`
Expected: FAIL ("cannot find 'Matcher' in scope").

- [ ] **Step 3: Implement the matcher**

`RecognitionKit/Sources/RecognitionKit/Matcher.swift`:

```swift
/// Scores each person as the MAX cosine similarity over their templates;
/// best person above threshold wins, else stranger.
public struct Matcher {
    public let threshold: Double
    public init(threshold: Double) { self.threshold = threshold }

    public func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        var best: (person: EnrolledPerson, score: Double)?
        for person in roster {
            let score = person.templates
                .map { embedding.cosineSimilarity(to: $0) }
                .max() ?? -1
            if best == nil || score > best!.score { best = (person, score) }
        }
        guard let b = best else {
            return MatchResult(person: nil, similarity: -1, isMatch: false)
        }
        let isMatch = b.score >= threshold
        return MatchResult(person: isMatch ? b.person : nil, similarity: b.score, isMatch: isMatch)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter MatcherTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add RecognitionKit/Sources/RecognitionKit/Matcher.swift \
        RecognitionKit/Tests/RecognitionKitTests/MatcherTests.swift
git commit -m "feat: roster matcher (max-over-templates + threshold, fail-closed)"
```

---

## Task 6: Assemble the RecognitionPipeline

**Files:**
- Create: `RecognitionKit/Sources/RecognitionKit/RecognitionPipeline.swift` (protocol + default impl)
- Test: `RecognitionKit/Tests/RecognitionKitTests/PipelineIntegrationTests.swift`

- [ ] **Step 1: Write the failing test** (uses fixtures from Task 3)

`RecognitionKit/Tests/RecognitionKitTests/PipelineIntegrationTests.swift`:

```swift
import XCTest
import CoreGraphics
import ImageIO
@testable import RecognitionKit

final class PipelineIntegrationTests: XCTestCase {
    private func loadFixture(_ name: String) throws -> CGImage {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "jpg"))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    func test_enrolledPersonMatches_strangerDoesNot() throws {
        let pipeline = DefaultRecognitionPipeline(threshold: 0.6)
        // Enrol person A from one crop; embed via the pipeline for the roster.
        let aTemplate = try pipeline.embed(face: loadFixture("personA_1"))
        let roster = [EnrolledPerson(name: "A", templates: [aTemplate])]

        let aProbe = try pipeline.embed(face: loadFixture("personA_2"))
        let bProbe = try pipeline.embed(face: loadFixture("personB_1"))

        XCTAssertTrue(pipeline.match(aProbe, against: roster).isMatch)
        XCTAssertFalse(pipeline.match(bProbe, against: roster).isMatch)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test --filter PipelineIntegrationTests`
Expected: FAIL ("cannot find 'DefaultRecognitionPipeline'").

- [ ] **Step 3: Implement the protocol and default pipeline**

`RecognitionKit/Sources/RecognitionKit/RecognitionPipeline.swift`:

```swift
import CoreGraphics

/// The shared-library seam: image in, recognition result out.
/// Knows nothing about cameras, app state, crypto, storage, or UI.
public protocol RecognitionPipeline {
    func detectFaces(in image: CGImage) -> [FaceBox]
    func embed(face: CGImage) throws -> Embedding
    func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult
}

public struct DefaultRecognitionPipeline: RecognitionPipeline {
    private let detector: FaceDetector
    private let embedder: FaceEmbedder
    private let matcher: Matcher

    public init(threshold: Double) {
        self.detector = FaceDetector()
        self.embedder = FaceEmbedder()
        self.matcher = Matcher(threshold: threshold)
    }

    public func detectFaces(in image: CGImage) -> [FaceBox] { detector.detectFaces(in: image) }
    public func embed(face: CGImage) throws -> Embedding { try embedder.embed(face: face) }
    public func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        matcher.match(e, against: roster)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd /Users/chm/dev/myclick-ios/RecognitionKit && swift test`
Expected: PASS (all RecognitionKit tests, including this integration test).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add RecognitionKit/Sources/RecognitionKit/RecognitionPipeline.swift \
        RecognitionKit/Tests/RecognitionKitTests/PipelineIntegrationTests.swift
git commit -m "feat: RecognitionPipeline protocol + DefaultRecognitionPipeline (the seam)"
```

---

## Task 7: Obscuring (app target)

**Files:**
- Create: `MyClick/Recognition/FaceObscurer.swift`
- Test: `MyClickTests/FaceObscurerTests.swift`

> App-target tests run on a simulator via the xcodebuild MCP `test_sim`. Add a `MyClickTests` unit-test target to the project if the scaffold did not create one.

- [ ] **Step 1: Write the failing test**

`MyClickTests/FaceObscurerTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class FaceObscurerTests: XCTestCase {
    private func solidImage(_ side: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Left half red, right half green so a blur at the boundary is detectable.
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side / 2, height: side))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: side / 2, y: 0, width: side / 2, height: side))
        return ctx.makeImage()!
    }

    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let cs = CGColorSpaceCreateDeviceRGB()
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8,
                            bytesPerRow: 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return px
    }

    func test_blursInsideBoxOnly() {
        let img = solidImage(100)
        // Box straddling the red/green seam; after blur the centre mixes colours.
        let out = FaceObscurer().obscure(img, blurring: [CGRect(x: 30, y: 30, width: 40, height: 40)])!
        let inside = pixel(out, 50, 50)        // near the seam, inside the box
        XCTAssertGreaterThan(inside[0], 20)     // some red bled in
        XCTAssertGreaterThan(inside[1], 20)     // some green bled in
        let outside = pixel(out, 5, 5)          // far corner, untouched red
        XCTAssertGreaterThan(outside[0], 200)
        XCTAssertLessThan(outside[1], 40)
    }

    func test_noBoxes_returnsEquivalentImage() {
        let img = solidImage(40)
        let out = FaceObscurer().obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Use xcodebuild MCP `test_sim` (scheme `MyClick`, the configured simulator), filtering to `FaceObscurerTests`.
Expected: FAIL ("cannot find 'FaceObscurer'").

- [ ] **Step 3: Implement the obscurer**

`MyClick/Recognition/FaceObscurer.swift`:

```swift
import CoreImage
import CoreGraphics

/// Gaussian-blurs the given face regions (top-left pixel coords) and returns a new image.
/// Fail-closed is the caller's responsibility: it passes every box it could not positively
/// confirm as a match.
struct FaceObscurer {
    var radius: Double = 18
    private let ctx = CIContext()

    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        let base = CIImage(cgImage: image)
        guard !boxes.isEmpty else { return image }
        let h = CGFloat(image.height)
        var out = base
        for box in boxes {
            // CIImage uses a bottom-left origin; FaceBox is top-left. Flip Y.
            let ciBox = CGRect(x: box.minX, y: h - box.maxY, width: box.width, height: box.height)
            let blurred = base
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: ciBox)
            out = blurred.composited(over: out)
        }
        return ctx.createCGImage(out, from: base.extent)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Use xcodebuild MCP `test_sim` filtering to `FaceObscurerTests`.
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add MyClick/Recognition/FaceObscurer.swift MyClickTests/FaceObscurerTests.swift
git commit -m "feat: CoreImage face-region Gaussian obscurer (Y-flip handled)"
```

---

## Task 8: Local plaintext roster store (app target)

**Files:**
- Create: `MyClick/Store/RosterStore.swift`
- Test: `MyClickTests/RosterStoreTests.swift`

- [ ] **Step 1: Write the failing test**

`MyClickTests/RosterStoreTests.swift`:

```swift
import XCTest
import RecognitionKit
@testable import MyClick

final class RosterStoreTests: XCTestCase {
    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }
    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(name: name, templates: [Embedding(values: (0..<512).map { _ in 0.1 })])
    }

    func test_persistsAndReloads() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        let s1 = RosterStore(fileURL: url)
        try s1.add(person("A"))
        let s2 = RosterStore(fileURL: url)
        XCTAssertEqual(s2.all().map(\.name), ["A"])
    }

    func test_renameAndDelete() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        try s.rename(p.id, to: "Annie")
        XCTAssertEqual(s.all().first?.name, "Annie")
        try s.delete(p.id)
        XCTAssertTrue(s.all().isEmpty)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

xcodebuild MCP `test_sim` filtering `RosterStoreTests`.
Expected: FAIL ("cannot find 'RosterStore'").

- [ ] **Step 3: Implement the store**

`MyClick/Store/RosterStore.swift`:

```swift
import Foundation
import RecognitionKit

/// Plaintext local roster. Crypto is deferred to a later slice; this type is intentionally
/// small and swappable so the Secure-Enclave-backed store can replace it wholesale.
final class RosterStore {
    private let fileURL: URL
    private var people: [EnrolledPerson]

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("roster.json")
        self.people = Self.load(from: self.fileURL)
    }

    func all() -> [EnrolledPerson] { people }

    func add(_ person: EnrolledPerson) throws {
        people.append(person)
        try save()
    }

    func rename(_ id: UUID, to name: String) throws {
        guard let i = people.firstIndex(where: { $0.id == id }) else { return }
        people[i].name = name
        try save()
    }

    func delete(_ id: UUID) throws {
        people.removeAll { $0.id == id }
        try save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(people).write(to: fileURL, options: .atomic)
    }

    private static func load(from url: URL) -> [EnrolledPerson] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([EnrolledPerson].self, from: data)
        else { return [] }
        return decoded
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

xcodebuild MCP `test_sim` filtering `RosterStoreTests`.
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add MyClick/Store/RosterStore.swift MyClickTests/RosterStoreTests.swift
git commit -m "feat: plaintext local roster store (add/rename/delete, swappable)"
```

---

## Task 9: FrameProcessor — the shared detect/embed/match/obscure trunk (app target)

**Files:**
- Create: `MyClick/Recognition/FrameProcessor.swift`
- Test: `MyClickTests/FrameProcessorTests.swift`

This is the single trunk both the live and shutter paths use. It takes a CGImage + roster, returns the obscured CGImage. Testable with a fake pipeline (no model, no camera).

- [ ] **Step 1: Write the failing test**

`MyClickTests/FrameProcessorTests.swift`:

```swift
import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// Fake pipeline: faces are injected; "match" succeeds only for embeddings whose first value
/// equals a known sentinel, so we can script matched vs stranger without a model.
private struct FakePipeline: RecognitionPipeline {
    var faces: [FaceBox]
    var matchedSentinel: Float
    func detectFaces(in image: CGImage) -> [FaceBox] { faces }
    func embed(face: CGImage) throws -> Embedding {
        // Encode the crop's width as the sentinel so distinct boxes map to distinct embeddings.
        Embedding(values: [Float(face.width)] + Array(repeating: 0, count: 511))
    }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        let isMatch = e.values[0] == matchedSentinel
        return MatchResult(person: nil, similarity: isMatch ? 1 : 0, isMatch: isMatch)
    }
}

final class FrameProcessorTests: XCTestCase {
    private func solid(_ w: Int, _ h: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    func test_collectsOnlyStrangerBoxes() throws {
        let img = solid(200, 200)
        // One face crop of width 40 (stranger), one of width 60 (matched sentinel = 60).
        let faces = [FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40)),
                     FaceBox(rect: CGRect(x: 100, y: 100, width: 60, height: 60))]
        let pipeline = FakePipeline(faces: faces, matchedSentinel: 60)
        var blurred: [CGRect] = []
        let obscurer = SpyObscurer { blurred = $0 }
        let proc = FrameProcessor(pipeline: pipeline, obscurer: obscurer)
        _ = proc.process(img, roster: [])
        XCTAssertEqual(blurred, [CGRect(x: 0, y: 0, width: 40, height: 40)])
    }

    func test_failClosed_blursFaceWhenEmbedThrows() throws {
        let img = solid(200, 200)
        let faces = [FaceBox(rect: CGRect(x: 10, y: 10, width: 30, height: 30))]
        let pipeline = ThrowingEmbedPipeline(faces: faces)
        var blurred: [CGRect] = []
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { blurred = $0 })
        _ = proc.process(img, roster: [])
        XCTAssertEqual(blurred, [CGRect(x: 10, y: 10, width: 30, height: 30)])
    }
}

private struct ThrowingEmbedPipeline: RecognitionPipeline {
    var faces: [FaceBox]
    struct E: Error {}
    func detectFaces(in image: CGImage) -> [FaceBox] { faces }
    func embed(face: CGImage) throws -> Embedding { throw E() }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}

/// Test double that records which boxes it was asked to blur.
struct SpyObscurer: ImageObscuring {
    let onBlur: ([CGRect]) -> Void
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        onBlur(boxes); return image
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

xcodebuild MCP `test_sim` filtering `FrameProcessorTests`.
Expected: FAIL ("cannot find 'FrameProcessor' / 'ImageObscuring'").

- [ ] **Step 3: Introduce the obscuring protocol + implement FrameProcessor**

Add to `MyClick/Recognition/FaceObscurer.swift` (so the real obscurer and the spy share a type):

```swift
protocol ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage?
}

extension FaceObscurer: ImageObscuring {}
```

`MyClick/Recognition/FrameProcessor.swift`:

```swift
import CoreGraphics
import RecognitionKit

/// The shared trunk for both the live viewfinder and the shutter:
/// detect -> embed -> match -> collect stranger boxes (fail-closed) -> obscure.
struct FrameProcessor {
    let pipeline: RecognitionPipeline
    let obscurer: ImageObscuring

    func process(_ image: CGImage, roster: [EnrolledPerson]) -> CGImage? {
        var blurBoxes: [CGRect] = []
        for face in pipeline.detectFaces(in: image) {
            guard let crop = image.cropping(to: face.rect),
                  let embedding = try? pipeline.embed(face: crop) else {
                blurBoxes.append(face.rect)   // fail-closed: cannot decide -> obscure
                continue
            }
            if !pipeline.match(embedding, against: roster).isMatch {
                blurBoxes.append(face.rect)
            }
        }
        return obscurer.obscure(image, blurring: blurBoxes)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

xcodebuild MCP `test_sim` filtering `FrameProcessorTests`.
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add MyClick/Recognition/FrameProcessor.swift MyClick/Recognition/FaceObscurer.swift \
        MyClickTests/FrameProcessorTests.swift
git commit -m "feat: FrameProcessor trunk shared by live + shutter paths (fail-closed)"
```

---

## Task 10: Camera layer (app target)

**Files:**
- Create: `MyClick/Camera/CameraSession.swift`
- Modify: `MyClick/Info.plist` (add `NSCameraUsageDescription`, `NSPhotoLibraryAddUsageDescription`)

This wraps `AVCaptureSession`. It is not unit-tested (needs device hardware); it is verified on device in Task 12. Keep it behind a small interface so the UI can be driven by a fake in previews.

- [ ] **Step 1: Add usage strings to Info.plist**

Add:
- `NSCameraUsageDescription` = "MyClick uses the camera to recognise your enrolled people and blur everyone else before a photo is saved."
- `NSPhotoLibraryAddUsageDescription` = "MyClick saves the obscured photo to your library. The original is never written to disk."

- [ ] **Step 2: Implement the camera session**

`MyClick/Camera/CameraSession.swift`:

```swift
import AVFoundation
import CoreImage
import CoreGraphics

protocol CameraSessionDelegate: AnyObject {
    /// Throttled live frames for the viewfinder loop (background queue).
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage)
}

final class CameraSession: NSObject {
    weak var delegate: CameraSessionDelegate?
    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "camera.myclick.session")
    private let ciContext = CIContext()
    private var photoCompletion: ((CGImage?) -> Void)?

    // Throttle detection to ~18fps regardless of camera frame rate.
    private var lastFrameTime: CFTimeInterval = 0
    private let minFrameInterval: CFTimeInterval = 1.0 / 18.0

    func configure() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        session.commitConfiguration()
    }

    func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
    func stop()  { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    /// Full-resolution capture; hands the in-memory frame to the completion. Never writes to disk.
    func capturePhoto(_ completion: @escaping (CGImage?) -> Void) {
        photoCompletion = completion
        photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    private func cgImage(from buffer: CMSampleBuffer) -> CGImage? {
        guard let pb = CMSampleBufferGetImageBuffer(buffer) else { return nil }
        return ciContext.createCGImage(CIImage(cvPixelBuffer: pb),
                                       from: CIImage(cvPixelBuffer: pb).extent)
    }
}

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ o: AVCaptureOutput, didOutput buffer: CMSampleBuffer,
                       from c: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= minFrameInterval else { return }
        lastFrameTime = now
        if let img = cgImage(from: buffer) { delegate?.cameraSession(self, didOutput: img) }
    }
}

extension CameraSession: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ o: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        defer { photoCompletion = nil }
        guard error == nil, let cg = photo.cgImageRepresentation() else {
            photoCompletion?(nil); return
        }
        photoCompletion?(cg)
    }
}
```

- [ ] **Step 3: Verify it builds**

xcodebuild MCP `build_sim` (scheme `MyClick`).
Expected: BUILD SUCCEEDED. (Runtime camera behaviour is verified on device in Task 12.)

- [ ] **Step 4: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add MyClick/Camera/CameraSession.swift MyClick/Info.plist
git commit -m "feat: AVCaptureSession camera layer (throttled video frames + in-memory photo)"
```

---

## Task 11: Shutter capture service — process, save obscured, zero original (app target)

**Files:**
- Create: `MyClick/Camera/CaptureService.swift`
- Test: `MyClickTests/CaptureServiceTests.swift`

The save-and-zero + fail-closed logic is unit-tested with a fake photo saver; the real `PHPhotoLibrary` write is verified on device in Task 12.

- [ ] **Step 1: Write the failing test**

`MyClickTests/CaptureServiceTests.swift`:

```swift
import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

private final class FakeSaver: PhotoSaving {
    var saved: [CGImage] = []
    func save(_ image: CGImage) async throws { saved.append(image) }
}

final class CaptureServiceTests: XCTestCase {
    private func solid() -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8,
                            bytesPerRow: 200, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        return ctx.makeImage()!
    }

    func test_savesExactlyOneObscuredAsset() async throws {
        let saver = FakeSaver()
        let proc = FrameProcessor(pipeline: NoFacePipeline(), obscurer: FaceObscurer())
        let service = CaptureService(processor: proc, saver: saver)
        try await service.capture(original: solid(), roster: [])
        XCTAssertEqual(saver.saved.count, 1)
    }

    func test_throwsAndSavesNothing_whenProcessingFails() async {
        let saver = FakeSaver()
        let proc = FrameProcessor(pipeline: NoFacePipeline(), obscurer: NilObscurer())
        let service = CaptureService(processor: proc, saver: saver)
        do {
            try await service.capture(original: solid(), roster: [])
            XCTFail("expected fail-closed throw")
        } catch {
            XCTAssertEqual(saver.saved.count, 0)  // never saved the original
        }
    }
}

private struct NoFacePipeline: RecognitionPipeline {
    func detectFaces(in image: CGImage) -> [FaceBox] { [] }
    func embed(face: CGImage) throws -> Embedding { Embedding(values: Array(repeating: 0, count: 512)) }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}
private struct NilObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { nil }
}
```

- [ ] **Step 2: Run test to verify it fails**

xcodebuild MCP `test_sim` filtering `CaptureServiceTests`.
Expected: FAIL ("cannot find 'CaptureService' / 'PhotoSaving'").

- [ ] **Step 3: Implement the capture service + photo saver**

`MyClick/Camera/CaptureService.swift`:

```swift
import Photos
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import RecognitionKit

protocol PhotoSaving {
    func save(_ image: CGImage) async throws
}

/// Writes a CGImage to the Photos library as a JPEG. Used for the obscured output only.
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

/// Shutter path: process the in-memory original, save ONLY the obscured result, fail-closed.
struct CaptureService {
    struct ProcessingFailed: Error {}
    let processor: FrameProcessor
    let saver: PhotoSaving

    func capture(original: CGImage, roster: [EnrolledPerson]) async throws {
        // Fail-closed: if we cannot produce a guaranteed-obscured image, save nothing.
        guard let obscured = processor.process(original, roster: roster) else {
            throw ProcessingFailed()
        }
        try await saver.save(obscured)
        // `original` is a local parameter; it goes out of scope here and is never written to disk.
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

xcodebuild MCP `test_sim` filtering `CaptureServiceTests`.
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add MyClick/Camera/CaptureService.swift MyClickTests/CaptureServiceTests.swift
git commit -m "feat: shutter capture service (save obscured only, fail-closed, no disk write)"
```

---

## Task 12: Enrolment + SwiftUI viewfinder/shutter, then device acceptance

**Files:**
- Create: `MyClick/Enrolment/EnrolmentModel.swift`
- Create: `MyClick/Enrolment/EnrolmentView.swift`
- Create: `MyClick/Viewfinder/ViewfinderModel.swift`
- Create: `MyClick/Viewfinder/ViewfinderView.swift`
- Modify: `MyClick/MyClickApp.swift` (root navigation)
- Test: `MyClickTests/EnrolmentModelTests.swift`

- [ ] **Step 1: Write the failing test for the enrolment gate**

`MyClickTests/EnrolmentModelTests.swift`:

```swift
import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

final class EnrolmentModelTests: XCTestCase {
    func test_acceptsOnlyExactlyOneFace() {
        XCTAssertFalse(EnrolmentModel.acceptsFrame(faceCount: 0))
        XCTAssertTrue(EnrolmentModel.acceptsFrame(faceCount: 1))
        XCTAssertFalse(EnrolmentModel.acceptsFrame(faceCount: 2))
    }

    func test_isCompleteAtTargetTemplateCount() {
        XCTAssertFalse(EnrolmentModel.isComplete(templateCount: 5, target: 6))
        XCTAssertTrue(EnrolmentModel.isComplete(templateCount: 6, target: 6))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

xcodebuild MCP `test_sim` filtering `EnrolmentModelTests`.
Expected: FAIL ("cannot find 'EnrolmentModel'").

- [ ] **Step 3: Implement the enrolment model (gate + collection logic)**

`MyClick/Enrolment/EnrolmentModel.swift`:

```swift
import SwiftUI
import CoreGraphics
import RecognitionKit

@MainActor
final class EnrolmentModel: ObservableObject {
    static let targetTemplates = 6   // tune in-spike (spec §12)

    @Published var name = ""
    @Published var captured: [Embedding] = []

    private let pipeline: RecognitionPipeline
    init(pipeline: RecognitionPipeline) { self.pipeline = pipeline }

    static func acceptsFrame(faceCount: Int) -> Bool { faceCount == 1 }
    static func isComplete(templateCount: Int, target: Int = targetTemplates) -> Bool {
        templateCount >= target
    }

    /// Called per live frame during enrolment. Accepts only exactly-one-face frames.
    func offer(frame: CGImage) {
        guard !Self.isComplete(templateCount: captured.count) else { return }
        let faces = pipeline.detectFaces(in: frame)
        guard Self.acceptsFrame(faceCount: faces.count),
              let crop = frame.cropping(to: faces[0].rect),
              let emb = try? pipeline.embed(face: crop) else { return }
        captured.append(emb)
        // The frame is not retained: we keep the embedding, not the image.
    }

    func finishedPerson() -> EnrolledPerson? {
        guard Self.isComplete(templateCount: captured.count), !name.isEmpty else { return nil }
        return EnrolledPerson(name: name, templates: captured)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

xcodebuild MCP `test_sim` filtering `EnrolmentModelTests`.
Expected: PASS (2 tests).

- [ ] **Step 5: Implement the SwiftUI surfaces (no new unit tests — verified on device)**

`MyClick/Viewfinder/ViewfinderModel.swift`:

```swift
import SwiftUI
import CoreGraphics
import RecognitionKit

@MainActor
final class ViewfinderModel: ObservableObject {
    @Published var displayImage: CGImage?
    let camera = CameraSession()
    private let processor: FrameProcessor
    private let store: RosterStore
    private let captureService: CaptureService
    private let work = DispatchQueue(label: "camera.myclick.viewfinder.process")

    init(threshold: Double = 0.6) {
        let pipeline = DefaultRecognitionPipeline(threshold: threshold)
        let obscurer = FaceObscurer()
        self.processor = FrameProcessor(pipeline: pipeline, obscurer: obscurer)
        self.store = RosterStore()
        self.captureService = CaptureService(
            processor: FrameProcessor(pipeline: pipeline, obscurer: obscurer),
            saver: PhotoLibrarySaver())
        camera.delegate = self
    }

    func start() { camera.configure(); camera.start() }
    func stop() { camera.stop() }

    func shutter() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            camera.capturePhoto { full in
                guard let full else { cont.resume(throwing: CaptureService.ProcessingFailed()); return }
                Task {
                    do { try await self.captureService.capture(original: full, roster: self.store.all())
                         cont.resume() }
                    catch { cont.resume(throwing: error) }
                }
            }
        }
    }
}

extension ViewfinderModel: CameraSessionDelegate {
    nonisolated func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        work.async {
            let out = self.processor.process(frame, roster: DispatchQueue.main.sync { self.store.all() })
            DispatchQueue.main.async { self.displayImage = out ?? nil }  // fail-closed: nil -> no clear frame
        }
    }
}
```

`MyClick/Viewfinder/ViewfinderView.swift`:

```swift
import SwiftUI

struct ViewfinderView: View {
    @StateObject private var model = ViewfinderModel()
    @State private var error: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = model.displayImage {
                Image(decorative: img, scale: 1, orientation: .up)
                    .resizable().scaledToFit()
            } else {
                ProgressView().tint(.white)   // fail-closed: nothing rendered until a safe frame exists
            }
            VStack {
                Spacer()
                Button {
                    Task {
                        do { try await model.shutter() }
                        catch { self.error = "Couldn't take a safe photo — nothing was saved." }
                    }
                } label: {
                    Circle().fill(.white).frame(width: 72, height: 72)
                }.padding(.bottom, 40)
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .alert("Capture failed", isPresented: .constant(error != nil)) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }
}
```

`MyClick/Enrolment/EnrolmentView.swift`:

```swift
import SwiftUI
import RecognitionKit

struct EnrolmentView: View {
    @StateObject var model: EnrolmentModel
    let onDone: (EnrolledPerson) -> Void

    var body: some View {
        VStack(spacing: 16) {
            TextField("Name", text: $model.name).textFieldStyle(.roundedBorder).padding()
            Text("Captured \(model.captured.count)/\(EnrolmentModel.targetTemplates) angles")
            // A live capture preview drives model.offer(frame:) — wired to a CameraSession here.
            Spacer()
            Button("Save") {
                if let person = model.finishedPerson() { onDone(person) }
            }
            .disabled(!EnrolmentModel.isComplete(templateCount: model.captured.count) || model.name.isEmpty)
        }
    }
}
```

Update `MyClick/MyClickApp.swift` so the root shows the viewfinder with a path into enrolment and a simple roster list (add/rename/delete via `RosterStore`).

- [ ] **Step 6: Build for the simulator**

xcodebuild MCP `build_sim` (scheme `MyClick`).
Expected: BUILD SUCCEEDED.

- [ ] **Step 7: Commit**

```bash
cd /Users/chm/dev/myclick-ios
git add MyClick/Enrolment MyClick/Viewfinder MyClick/MyClickApp.swift MyClickTests/EnrolmentModelTests.swift
git commit -m "feat: enrolment gate + SwiftUI viewfinder/shutter wiring (live + capture paths)"
```

- [ ] **Step 8: Device acceptance (manual — the real success gate)**

> STOP and hand to Carl. This requires installing on a physical iPhone 12+ and Carl's explicit per-session permission to install (his convention). Do not install without asking.

Numbered device test list, scoped to this slice:
1. Grant camera + photo-add permissions on first launch.
2. Enrol yourself (~6 angles); confirm the exactly-one-face gate rejects 0-face and 2-face frames.
3. Enrol a second consenting adult.
4. Point the camera at both enrolled people: both stay sharp.
5. Point at a third (un-enrolled) consenting adult: their face blurs reliably across angles, distances, lighting.
6. Confirm the viewfinder feels real-time (~15-20fps), not a slideshow.
7. Press the shutter with a stranger in frame; open Photos and confirm the saved photo has the stranger blurred.
8. Confirm no unobscured original appears anywhere (Photos, Files).
9. Trigger a fail-closed case (cover the lens / force no decision) and confirm nothing unsafe is shown or saved.

---

## Self-review (run before execution)

**Spec coverage check (spec section -> task):**
- §2 enrolment / viewfinder / shutter -> Tasks 12 / 12 / 11.
- §5 seam (types, protocol, embedder contract, matching policy) -> Tasks 2, 3, 4, 5, 6.
- §6 components: camera 10, enrolment 12, store 8, obscuring 7, UI 12.
- §7 three paths -> FrameProcessor (9) shared by viewfinder (12) and shutter (11); enrolment path (12).
- §8 privacy invariants -> shutter no-disk + fail-closed (11), stranger embeddings not persisted (9, by construction), enrolment keeps vector not image (12), fail-closed everywhere (7, 9, 11, 12).
- §9 reuse -> Tasks 1 (model), 3 (embedder lift).
- §10 success bar -> Task 12 Step 8 device acceptance.
- §11 testing -> pipeline unit tests (2-6), obscuring (7), enrolment gate (12), privacy assertions (11), device run (12).
- §12 open decisions -> repo location (resolved: dedicated repo), template count (6, Task 12), threshold (0.6 starting, Tasks 6/12), blur method (CoreImage Gaussian, Task 7), branch name (Conventions block).

**Placeholder scan:** none — every code step shows complete code; no "TBD"/"add error handling"/"similar to Task N".

**Type consistency:** `Embedding`, `FaceBox`, `EnrolledPerson`, `MatchResult`, `RecognitionPipeline`, `FrameProcessor`, `ImageObscuring`, `FaceObscurer`, `RosterStore`, `CameraSession`, `CaptureService`, `PhotoSaving`, `EnrolmentModel`, `ViewfinderModel` used consistently across tasks; `process(_:roster:)`, `obscure(_:blurring:)`, `embed(face:)`, `match(_:against:)`, `detectFaces(in:)` signatures match their definitions.

**Known follow-ups (not Slice 1):** encrypt the roster store (crypto slice); viewfinder/face-box temporal desync tuning (spec §7.1, validated on device); orientation handling for non-`.up` capture (revisit if device test 7 shows rotated boxes).
