# Obscure Styles v2 — Phase 3 Implementation Plan (Fake Depth-of-Field Option)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the fake depth-of-field OPTION to the Light Table — a deliberate per-photo action from the floating Action Toolbar (pill) that keeps recognised people tack sharp via Vision person-INSTANCE segmentation and melts everything else into lens bokeh, while stranger heads keep anonymity-grade obscuring regardless of the scene blur.

**Architecture:** One new Vision seam, `PersonInstanceMasker`, turns "these kept faces" into a full-resolution union mask of their person instances (with the four-instance-cap crop-recovery mitigation). One new renderer, `DepthOfFieldRenderer`, composites the sharp subjects over a Gaussian bokeh scene with `CIBlendWithMask` (the exact composite primitive the existing obscurers use) and then runs the EXISTING `ImageObscuring` styled-heads pass ON TOP — so the PROTOCOL.md §7.10 anonymity floor is structural, not configured. `LightTableSession` gains a per-photo DoF flag (persisted on the encrypted sidecar exactly like `styleToken`) and a single render ROUTER every edit path uses, so a restyle or face-fix can never silently drop the lens look. The pill gains an aperture toggle; the destination lens and the seal path inherit DoF automatically because both build on the reviewed render; the provenance stamp vocabulary gains a `dof` field.

**Tech Stack:** Swift / SwiftUI, Vision (`VNGeneratePersonInstanceMaskRequest`, iOS 17+), CoreImage (`CIGaussianBlur`, `CIBlendWithMask`, `CIMaximumCompositing`), XCTest, XcodeGen. No new dependencies.

**Spec:** [docs/superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md](../specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) — this plan implements **§4.1 (fake depth-of-field)** and **§8 (multi-person DoF specifics)**, under the **§2 taxonomy** (DoF is an OPTION, not a style: a deliberate per-photo act, never a default, never cascaded), the **§9 anonymity gate** (DoF bullet), and the **§10 spec ripples** (provenance vocabulary).

**Normative privacy floor (already in force — cite, do not change):** `PROTOCOL.md` §7.10 in the public `myclick-protocol` repo, *"The obscuring fill: style vocabulary and per-style anonymity floors"*, already carries the DoF floor verbatim: *"**Depth-of-field scene treatments:** any treatment that melts a scene into a lens look (however gentle) additionally renders **anonymity-grade obscuring on every stranger head, regardless of the scene blur radius**. A subtle background bokeh never dilutes the anonymisation of a stranger's face."* **No protocol change is needed by this plan** — the implementation conforms to existing normative text. ("Protocol spec first, code second" is satisfied: the spec came first, on 2026-07-07.)

## Contents

- [Scope — this plan and NOT this plan](#scope--this-plan-and-not-this-plan)
- [Repo / branch discipline](#repo--branch-discipline)
- [Global Constraints](#global-constraints)
- [File structure](#file-structure)
- [Task 1: PersonInstanceMasker](#task-1-personinstancemasker--kept-instance-union-mask-with-the-4-cap-mitigation)
- [Task 2: DepthOfFieldRenderer](#task-2-depthoffieldrenderer--sharp-subjects-over-bokeh-styled-stranger-heads-on-top)
- [Task 3: Per-photo DoF persistence](#task-3-per-photo-dof-persistence-sidecar-flag)
- [Task 4: Session DoF state + the render router](#task-4-lighttablesession-dof-state--the-one-render-router)
- [Task 5: Pill toggle + surface wiring](#task-5-pill-toggle--surface-wiring-loupe-editor-lens-key)
- [Task 6: Provenance vocabulary](#task-6-provenance-vocabulary-dof)
- [Task 7: Full pass + device verification](#task-7-full-test-pass--device-verification-list)

## Scope — this plan and NOT this plan

**In scope (Phase 3):**

1. **`PersonInstanceMasker`** — person-INSTANCE segmentation (`VNGeneratePersonInstanceMaskRequest`); the union of ALL recognised (kept) instances' masks, per-pixel (spec §8: interleaved stranger/subject bodies resolve correctly); the **four-instance-cap mitigation** (Apple's API returns at most the 4 most prominent people — re-run segmentation on crops centred on each recognised face beyond the cap and stitch the masks); fail-closed: if segmentation fails entirely, DoF is UNAVAILABLE for that photo — never a leak.
2. **`DepthOfFieldRenderer`** — masked sharp subjects over a bokeh background (blurred-composite via `CIBlendWithMask`; see the choice note in Task 2), with the styled/obscured stranger heads composited AFTER the scene blur so the §7.10 anonymity floor is preserved and the style stays crisp.
3. **Session per-photo DoF state + pill action** — a persisted per-photo flag (sibling of `styleToken` / `setStyleOverride`), an aperture toggle on the floating Action Toolbar (blue when active, haptic via the pill's existing `Haptics.tap()` dispatch), applying/removing DoF re-renders the photo pre-develop from the encrypted original (lossless/toggleable until developed; develop locks it).
4. **Style + lens + seal integration** — the per-photo style override still applies to stranger heads on a DoF photo (the router guarantees it); a DoF'd photo lensing to a Click shows DoF + that Click's consent set (the lens and seal paths build on the reviewed render, plus an explicit `dofApplied` field on the lens cache key).
5. **Provenance vocabulary** — the stamp gains a `dof` field (ADR-0014 additive-field pattern; no schema bump), threaded from the sidecar and shown in the on-device report.
6. **Device verification list** — the numbered human test table for the build that ships this.

**Explicitly OUT of scope — LATER enhancements (named, not planned here):**

- **Mode A true-depth tier** (spec §8 "Quality tiers"): capture-time `AVDepthData` driving a real per-pixel bokeh falloff. A later enhancement; THIS plan is the segmentation-based tier, applied at the Light Table pre-develop, which is also the Mode B tier and the Mode A fallback.
- **Depth-falloff tuning** (spec §8 "Physics honesty" / §12): v1 takes the "accept the impossibility" answer — every kept subject is equally sharp at one flat scene-blur radius (a named constant). Distance-scaled sharpness is the open tuning question, not built now.
- **The removal tool** (spec §4.2) — the other Option. Separate plan (bench on `feature/remove_people`).
- **Per-Click house styles / per-photo-per-Click tweaks** (spec §6 layers 3 and 5) — separate plans. Interplay is already correct by construction here: DoF NEVER cascades (it is an option), and a destination copy inherits DoF from the reviewed render while its consent re-blur renders in that copy's effective style.

## Repo / branch discipline

- **Code repo:** the myClick iOS worktree; app code lives under `ios/`. All paths below are repo-relative.
- **Branch:** engineering code branches off **`staging`** — but this plan builds directly on Obscure Styles Phase 1 + Phase 2 work (`ObscureStyle`, `StyleFill.Quality`, the styles rack, `DestinationRender`, `DestinationLensEngine`, `StreamSharedCopy`), which at authoring time (2026-07-08) live on the **`feat/general2`** integration branch, not yet on `staging`. **Ask Carl which base carries Phases 1+2 at execution time and branch from that.** Suggested branch name: `feat/dof-option`.
- **Concurrent-edit caution:** at authoring time another session is actively editing the lens-preview area of `ios/MyClick/Review/LightTable/LightTableView.swift` (`LensedCentrePicture` / lens chrome). Line numbers in that file WILL have drifted — anchor every edit on the quoted code excerpts, never on line numbers, and re-read the anchor region before editing.
- The `.xcodeproj` is git-ignored and XcodeGen-generated: after ADDING any file, run `cd ios && xcodegen generate` before building or testing.
- Push to origin after every task's commit lands (off-machine backup discipline).

## Global Constraints

- **Min target:** iOS 17+, iPhone 12+ (`VNGeneratePersonInstanceMaskRequest` is iOS 17+ — no `#available` gate needed; do not change `project.yml` deployment settings).
- **No third-party dependencies.** Vision / CoreImage / SwiftUI / UIKit only.
- **DoF is an OPTION, never a style (spec §2):** never a default, never cascaded, never applied by anything other than an explicit user action on the specific photo. It must NOT become an `ObscureStyle` case, must NOT appear in the style picker or Settings swatches, and must NOT ride the style cascade.
- **Fail-closed:** if the instance segmenter cannot resolve the photo (Vision error, zero instances, no kept face matching any instance), the option is UNAVAILABLE — nothing is rendered, nothing is persisted, `lastError` surfaces a plain-English reason. A kept face the cap-mitigation cannot recover melts into the bokeh (over-blur — safe); it never causes an under-blur.
- **Anonymity floor (PROTOCOL.md §7.10, normative):** stranger heads render at anonymity grade in the photo's effective obscure style REGARDLESS of the scene blur radius — enforced structurally by compositing the styled heads AFTER the scene blur via the existing `ImageObscuring` pass, which also keeps the style texture crisp (a mosaic melted into bokeh would read as a smudge again — spec §1's exact failure).
- **No persistent biometric for unconsented faces:** the masker and renderer consume only the already-decided `FaceRecord` sets (rects + flags); nothing here touches embeddings or creates a biometric.
- **On-device only:** segmentation, rendering, and the provenance stamp all run on-device. No new server data-flow.
- **Develop is the leak boundary:** DoF re-renders the encrypted pocket render pre-develop; the encrypted original is untouched, so the option flips freely (lossless) until develop, which locks it. Nothing here writes to Apple Photos outside the existing gated `saveToMyPhotos` / `commit` paths.
- **Consent re-blur is a hard invariant:** a destination copy of a DoF photo still re-blurs non-consented members, fail-closed, in that copy's style (`DestinationRender` / `StreamSharedCopy` on top of the reviewed DoF render). Never de-automate it.
- **UI conventions:** monochrome + single blue action accent; the DoF pill toggle is icon-only, blue when active (`accentWhenOn`, like the Styles toggle); haptics via the pill's existing dispatch (`Haptics.tap()`); user-facing copy says "photographer", never "capturer"; founder voice, honest about limits ("Depth of field isn't available for this photo.").
- **No emojis** in code, docs, or commits.
- **xcodegen before builds:** run `cd ios && xcodegen generate` after adding files.
- **Tests:** target **`MyClickTests`**, scheme **`MyClick`** (project `ios/MyClick.xcodeproj`, test plan `ios/MyClick.xctestplan`). Run from `ios/`:
  ```
  xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
    -only-testing:MyClickTests/<ClassName>
  ```
  CI runs the suite with `-parallel-testing-enabled NO` (simulator GPU/Vision contention, issue #280) — the new CoreImage/Vision tests assume serial execution.
- **Vision-on-simulator honesty:** the POSITIVE instance-segmentation path (a real person resolving to a mask) cannot be unit-tested with synthetic images and there is no bundle-fixture convention in `MyClickTests` (all image tests build `CGImage`s in code). The unit tests therefore pin (a) the pure association/mitigation logic against synthetic label maps, (b) the renderer's compositing against a stubbed masker, and (c) the fail-closed nil paths against real Vision on a blank image (nil either way — no people, or Vision unavailable). The positive path is device truth: Task 7's list covers it, and the workshop already proved the API on real bench photos.

## File structure

| File | Responsibility |
| --- | --- |
| `ios/MyClick/Recognition/PersonInstanceMasker.swift` (new) | `PersonInstanceMasking` protocol + Vision implementation: kept-instance union mask, 4-cap crop recovery, pure association helpers |
| `ios/MyClick/Recognition/DepthOfFieldRenderer.swift` (new) | `DepthOfFieldRendering` protocol + renderer: bokeh composite + styled stranger heads on top |
| `ios/MyClick/Store/Pocket/PocketJournal.swift` (modify) | `PocketRecord.dof` sidecar field (optional, legacy-tolerant) |
| `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (modify) | `update(_:render:faces:styleToken:dof:)`, `PocketItem.dof`, `loadAll` surfacing |
| `ios/MyClick/Review/LightTable/LightTableFrame.swift` (modify) | `LightTableFrame.dofApplied` |
| `ios/MyClick/Review/LightTable/LightTableSession.swift` (modify) | `dofPhotos` set, `isDepthOfField`, `setDepthOfField`, the `rerender` router, `applyFaceFix(dof:)` |
| `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift` (modify) | `ToggleSpec.depthOfField` catalogue entry |
| `ios/MyClick/Review/LightTable/LightTableView.swift` (modify) | DoF pill toggle in `lightTableTools(for:)`; `dofApplied` threaded into the lens key |
| `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift` (modify) | loupe editor re-obscures through the session router (never drops DoF) |
| `ios/MyClick/Review/LightTable/Publish/DestinationLensEngine.swift` (modify) | `Key.dofApplied` (cache-correctness belt-and-braces) |
| `ios/MyClick/Provenance/ProvenanceStamp.swift` (modify) | `dof` stamp field (encode / decode / `from(record:)`) |
| `ios/MyClick/Settings/ProvenanceReportView.swift` (modify) | per-photo report row shows "Depth of field" |
| `ios/MyClickTests/PersonInstanceMaskerTests.swift` (new) | Task 1 tests |
| `ios/MyClickTests/DepthOfFieldRendererTests.swift` (new) | Task 2 tests |
| `ios/MyClickTests/LightTable/PocketDoFPersistenceTests.swift` (new) | Task 3 tests |
| `ios/MyClickTests/LightTable/LightTableSessionDoFTests.swift` (new) | Task 4 tests |
| `ios/MyClickTests/LightTable/DepthOfFieldWiringTests.swift` (new) | Task 5 tests |
| `ios/MyClickTests/Provenance/ProvenanceStampTests.swift` (modify) | Task 6 tests |

---

### Task 1: PersonInstanceMasker — kept-instance union mask with the 4-cap mitigation

The production successor to the Stage-0 bench spike (`InpaintStage.swift`, commit `f1934244`, bench-only): the same `VNGeneratePersonInstanceMaskRequest` → label-map association → `generateScaledMaskForImage` union, adapted from the bench's Vision-normalised bottom-left face boxes to the app's top-left pixel `FaceRecord.rect`s, plus the crop-recovery mitigation for the four-instance cap the bench only *detected*.

**Files:**
- Create: `ios/MyClick/Recognition/PersonInstanceMasker.swift`
- Test: `ios/MyClickTests/PersonInstanceMaskerTests.swift`

**Interfaces:**
- Consumes: nothing new (Vision, CoreImage; `FaceRecord.rect` convention — full-res image pixels, TOP-LEFT origin, per `ios/MyClick/Store/Pocket/PocketJournal.swift`).
- Produces (Task 2 relies on these exact names):
  - `protocol PersonInstanceMasking { func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? }`
  - `struct PersonInstanceMasker: PersonInstanceMasking` with testable statics `bestInstance(forFaceRect:imageSize:labelMap:instances:) -> (instance: Int?, coverage: Double)` and `capMitigationNeeded(instanceCount:unmatchedKeptCount:) -> Bool`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/PersonInstanceMaskerTests.swift`:

```swift
import XCTest
import CoreGraphics
import CoreVideo
import CoreImage
@testable import MyClick

final class PersonInstanceMaskerTests: XCTestCase {

    // MARK: helpers

    /// A OneComponent8 label map whose pixel values come from `fill(x, y)` (top-left origin —
    /// the same row order Vision's `instanceMask` buffer uses).
    private func labelMap(width: Int, height: Int, fill: (Int, Int) -> UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_OneComponent8, nil, &buffer)
        let map = buffer!
        CVPixelBufferLockBaseAddress(map, [])
        let base = CVPixelBufferGetBaseAddress(map)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(map)
        for y in 0..<height {
            for x in 0..<width { base[y * bytesPerRow + x] = fill(x, y) }
        }
        CVPixelBufferUnlockBaseAddress(map, [])
        return map
    }

    /// A featureless grey image — real Vision finds no person instances in it, so it drives the
    /// fail-closed nil paths without any bundle fixture.
    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    // MARK: label-map association (pure logic, synthetic buffers)

    func test_bestInstance_picksDominantLabelUnderFaceBox() {
        // Instance 1 fills the left half of the map, instance 2 the right half.
        let map = labelMap(width: 100, height: 100) { x, _ in x < 50 ? 1 : 2 }
        // Face box over the LEFT region of a 1000x1000 image (top-left pixel coords).
        let (instance, coverage) = PersonInstanceMasker.bestInstance(
            forFaceRect: CGRect(x: 100, y: 400, width: 200, height: 200),
            imageSize: CGSize(width: 1000, height: 1000),
            labelMap: map, instances: IndexSet([1, 2]))
        XCTAssertEqual(instance, 1)
        XCTAssertGreaterThan(coverage, 0.9)
    }

    func test_bestInstance_ignoresLabelsOutsideInstanceSet() {
        let map = labelMap(width: 50, height: 50) { _, _ in 3 }
        let (instance, _) = PersonInstanceMasker.bestInstance(
            forFaceRect: CGRect(x: 0, y: 0, width: 500, height: 500),
            imageSize: CGSize(width: 500, height: 500),
            labelMap: map, instances: IndexSet([1, 2]))
        XCTAssertNil(instance)
    }

    func test_bestInstance_backgroundOnly_returnsNoInstance() {
        let map = labelMap(width: 50, height: 50) { _, _ in 0 }
        let (instance, coverage) = PersonInstanceMasker.bestInstance(
            forFaceRect: CGRect(x: 10, y: 10, width: 100, height: 100),
            imageSize: CGSize(width: 500, height: 500),
            labelMap: map, instances: IndexSet([1]))
        XCTAssertNil(instance)
        XCTAssertEqual(coverage, 0)
    }

    // MARK: cap-mitigation decision (pure)

    func test_capMitigation_firesOnlyAtTheCapWithUnmatchedFaces() {
        XCTAssertTrue(PersonInstanceMasker.capMitigationNeeded(instanceCount: 4, unmatchedKeptCount: 1))
        XCTAssertFalse(PersonInstanceMasker.capMitigationNeeded(instanceCount: 3, unmatchedKeptCount: 1))
        XCTAssertFalse(PersonInstanceMasker.capMitigationNeeded(instanceCount: 4, unmatchedKeptCount: 0))
    }

    // MARK: fail-closed against real Vision

    /// No people in frame -> nil (Vision returns no instances). If the simulator cannot run the
    /// instance model at all, the perform throws and the masker STILL returns nil — the fail-closed
    /// contract is what this pins, on every runner.
    func test_keptUnionMask_noPeople_returnsNil() {
        let masker = PersonInstanceMasker()
        XCTAssertNil(masker.keptUnionMask(in: blank(96),
                                          keptFaceRects: [CGRect(x: 8, y: 8, width: 32, height: 32)]))
    }

    func test_keptUnionMask_emptyKeptSet_returnsNil() {
        XCTAssertNil(PersonInstanceMasker().keptUnionMask(in: blank(96), keptFaceRects: []))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/PersonInstanceMaskerTests
```
Expected: BUILD FAILS — `cannot find 'PersonInstanceMasker' in scope`.

- [ ] **Step 3: Write the implementation**

Create `ios/MyClick/Recognition/PersonInstanceMasker.swift`:

```swift
import CoreImage
import CoreGraphics
import CoreVideo
import Vision
import os

/// Produces the UNION mask of the person INSTANCES that contain a photo's KEPT faces (white =
/// keep sharp), for the fake depth-of-field option (Obscure Styles spec section 4.1 / section 8).
/// Instance segmentation — not the whole-frame `PersonSegmenter` silhouette — because DoF must
/// keep ONLY the recognised people sharp: per-pixel instance masks resolve interleaved
/// stranger/subject bodies (a stranger's arm across your child's shoulder) correctly.
/// The protocol lets tests inject a fake; the real implementation runs Vision synchronously
/// (one-shot still path only — never per live frame).
protocol PersonInstanceMasking {
    /// A full-resolution mask (white = the union of every person instance containing a kept face)
    /// as a CIImage at the input image's size, or nil on ANY failure — a Vision error, zero
    /// instances, or no kept face matching any instance. `keptFaceRects` are full-res image
    /// pixels, TOP-LEFT origin (the `FaceRecord.rect` convention). The caller treats nil as
    /// "depth-of-field UNAVAILABLE for this photo" (fail-closed: the option refuses; nothing is
    /// rendered or persisted — never a leak).
    func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage?
}

/// Real Vision implementation: `VNGeneratePersonInstanceMaskRequest` (iOS 17+), the production
/// successor of the Stage-0 bench spike (`InpaintStage.swift`, commit f1934244) — the same
/// label-map association and `generateScaledMaskForImage` union, adapted to top-left pixel face
/// rects, plus CROP RECOVERY for Apple's four-instance cap (spec section 8).
struct PersonInstanceMasker: PersonInstanceMasking {
    /// Apple's instance API returns at most the 4 most prominent people (spec section 8). When the
    /// cap is hit and a kept face matched no instance, `keptUnionMask` re-runs segmentation on a
    /// crop around that face and stitches the recovered mask in — so a recognised person outside
    /// the top four is still recovered.
    static let visionInstanceCap = 4

    /// Minimum fraction of a kept face's box that an instance's label pixels must cover before
    /// the association is accepted — the same 0.10 floor the Stage-0 bench used: the face box
    /// sits inside its person's mask, so genuine matches score high; the floor only rejects
    /// grazing overlaps from adjacent people.
    static let minFaceCoverage = 0.10

    /// The recovery crop's side around an unmatched kept face, as a multiple of the face box's
    /// longest side. 4x gives the instance model head + torso context to find the person.
    static let recoveryCropScale: CGFloat = 4.0

    private static let log = Logger(subsystem: "camera.myclick", category: "PersonInstanceMasker")

    func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? {
        guard !keptFaceRects.isEmpty, image.width > 0, image.height > 0 else { return nil }
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)

        let request = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // Fail-closed: the DoF option is simply unavailable for this photo. Log loud so a
            // Vision failure is visible in Console.app, not a silent "DoF never works" report.
            Self.log.error("Person-instance segmentation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        let instances = observation.allInstances
        guard !instances.isEmpty else { return nil }

        // Associate each kept face with the instance whose label pixels best cover its box.
        var matched = IndexSet()
        var unmatchedRects: [CGRect] = []
        for rect in keptFaceRects {
            let (best, coverage) = Self.bestInstance(forFaceRect: rect, imageSize: extent.size,
                                                     labelMap: observation.instanceMask,
                                                     instances: instances)
            if let best, coverage >= Self.minFaceCoverage {
                matched.insert(best)
            } else {
                unmatchedRects.append(rect)
            }
        }

        // Union of every matched instance at full image resolution — ONE call does the union
        // (spec section 8: the union of ALL recognised instances' masks stays sharp, per-pixel).
        var union: CIImage?
        if !matched.isEmpty {
            do {
                let buffer = try observation.generateScaledMaskForImage(forInstances: matched,
                                                                        from: handler)
                union = CIImage(cvPixelBuffer: buffer)
            } catch {
                Self.log.error("Union mask generation failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        // THE FOUR-INSTANCE-CAP MITIGATION (spec section 8): Vision returns at most the 4 most
        // prominent people, so a recognised subject in a crowd can miss out. Re-run segmentation
        // on a crop centred on each unmatched kept face and stitch the recovered mask in. A crop
        // that still fails just leaves that subject in the bokeh (over-blur — safe, never a leak).
        if Self.capMitigationNeeded(instanceCount: instances.count,
                                    unmatchedKeptCount: unmatchedRects.count) {
            for rect in unmatchedRects {
                guard let recovered = recoveredMask(around: rect, in: image) else {
                    Self.log.info("Cap recovery found no instance for a kept face; it stays soft (over-blur only).")
                    continue
                }
                union = union.map {
                    recovered.applyingFilter("CIMaximumCompositing",
                                             parameters: [kCIInputBackgroundImageKey: $0])
                } ?? recovered
            }
        }

        guard let union else { return nil }   // no kept face resolved to ANY instance — unavailable
        // Normalise onto an opaque black full-extent canvas: a stitched crop mask has a PARTIAL
        // extent, and a downstream clamp/feather of a partial mask would smear its edge colour
        // outward. Max-compositing over black yields a well-defined full-extent grayscale mask.
        let black = CIImage(color: CIColor.black).cropped(to: extent)
        return union
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: black])
            .cropped(to: extent)
    }

    /// CAP RECOVERY for one unmatched kept face: crop a square `recoveryCropScale` x the face's
    /// longest side around it, re-run instance segmentation on the crop (the face is now dominant,
    /// so it survives the top-4 ranking), pick its instance, and translate the crop's mask back
    /// into full-image position. nil when the crop yields nothing — the caller degrades to
    /// over-blur for that face, never a leak.
    private func recoveredMask(around faceRect: CGRect, in image: CGImage) -> CIImage? {
        let imageRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let side = max(faceRect.width, faceRect.height) * Self.recoveryCropScale
        let crop = CGRect(x: faceRect.midX - side / 2, y: faceRect.midY - side / 2,
                          width: side, height: side).intersection(imageRect).integral
        guard crop.width >= 32, crop.height >= 32, let cropped = image.cropping(to: crop) else {
            return nil
        }

        let request = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cropped, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let observation = request.results?.first else { return nil }
        let instances = observation.allInstances
        guard !instances.isEmpty else { return nil }

        // The face's rect translated into the crop's local (top-left) pixel space.
        let localFace = faceRect.offsetBy(dx: -crop.minX, dy: -crop.minY)
        let (best, coverage) = Self.bestInstance(forFaceRect: localFace, imageSize: crop.size,
                                                 labelMap: observation.instanceMask,
                                                 instances: instances)
        guard let best, coverage >= Self.minFaceCoverage else { return nil }
        let buffer: CVPixelBuffer
        do {
            buffer = try observation.generateScaledMaskForImage(forInstances: IndexSet(integer: best),
                                                                from: handler)
        } catch { return nil }
        // Place the crop-sized mask at the crop's position in FULL-IMAGE CoreImage space
        // (bottom-left origin): CI y of the crop's lower edge = imageHeight - crop.maxY(top-left).
        let mask = CIImage(cvPixelBuffer: buffer)
        return mask.transformed(by: CGAffineTransform(translationX: crop.minX,
                                                      y: CGFloat(image.height) - crop.maxY))
    }

    /// Whether the cap mitigation should run: Vision maxed out its instance budget AND at least
    /// one kept face found no instance. Below the cap an unmatched face means Vision genuinely
    /// saw no person there — a crop re-run has nothing more to find.
    static func capMitigationNeeded(instanceCount: Int, unmatchedKeptCount: Int) -> Bool {
        instanceCount >= visionInstanceCap && unmatchedKeptCount > 0
    }

    /// Scans the LOW-RES instance label map (UInt8, pixel value = instance label, 0 = background)
    /// inside the face box and returns the instance with the highest fractional coverage.
    /// `faceRect` is TOP-LEFT-origin pixels of an image of `imageSize`; the label map's rows also
    /// run top-to-bottom, so the mapping is a plain proportional scale (no y-flip — unlike the
    /// Vision-normalised bottom-left boxes the Stage-0 bench converted).
    static func bestInstance(forFaceRect faceRect: CGRect, imageSize: CGSize,
                             labelMap: CVPixelBuffer,
                             instances: IndexSet) -> (instance: Int?, coverage: Double) {
        guard imageSize.width > 0, imageSize.height > 0, !instances.isEmpty else { return (nil, 0) }
        CVPixelBufferLockBaseAddress(labelMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labelMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labelMap) else { return (nil, 0) }
        let mw = CVPixelBufferGetWidth(labelMap)
        let mh = CVPixelBufferGetHeight(labelMap)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(labelMap)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let x0 = max(0, Int(faceRect.minX / imageSize.width * CGFloat(mw)))
        let x1 = min(mw, Int(faceRect.maxX / imageSize.width * CGFloat(mw)) + 1)
        let y0 = max(0, Int(faceRect.minY / imageSize.height * CGFloat(mh)))
        let y1 = min(mh, Int(faceRect.maxY / imageSize.height * CGFloat(mh)) + 1)
        guard x1 > x0, y1 > y0 else { return (nil, 0) }

        var counts: [Int: Int] = [:]
        var total = 0
        for y in y0..<y1 {
            let row = ptr + y * bytesPerRow
            for x in x0..<x1 {
                let label = Int(row[x])
                if label != 0 { counts[label, default: 0] += 1 }
                total += 1
            }
        }
        guard total > 0,
              let (bestLabel, bestCount) = counts.filter({ instances.contains($0.key) })
                  .max(by: { $0.value < $1.value })
        else { return (nil, 0) }
        return (bestLabel, Double(bestCount) / Double(total))
    }
}
```

- [ ] **Step 4: Run the test to verify it passes**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/PersonInstanceMaskerTests
```
Expected: TEST SUCCEEDED — 6 tests pass.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Recognition/PersonInstanceMasker.swift ios/MyClickTests/PersonInstanceMaskerTests.swift
git commit -m "feat(dof): PersonInstanceMasker — kept-instance union mask with 4-cap crop recovery"
```

---

### Task 2: DepthOfFieldRenderer — sharp subjects over bokeh, styled stranger heads on top

**Renderer approach — decided: blurred-composite via `CIBlendWithMask`,** not `CIMaskedVariableBlur`. Reasons: (1) `CIBlendWithMask` is the exact composite primitive both existing obscurers already use (`SegmentationObscurer.swift` and `EllipseObscurer.swift` composite their fills with it) — same filter, same mask conventions, proven against this codebase's masks; (2) `CIMaskedVariableBlur` appears NOWHERE in the codebase and its single-pass variable kernel is harder to reason about at extreme radii; (3) the blurred-composite gives two independent dials (scene radius, mask feather) that map 1:1 onto the spec's open tuning question. The composite goes through the existing `renderObscured(_:from:)` heap-copy helper (`ObscurerSupport.swift`) so the burst-memory IOSurface discipline is inherited.

**Layer order is the privacy argument:** DoF base first (sharp union over bokeh), THEN the existing `ImageObscuring` styled-heads pass on top of it. That makes the §7.10 floor structural (the head fill is applied at full anonymity grade after — and regardless of — the scene blur) and keeps the style texture crisp. Note: the styled-heads pass runs `SegmentationObscurer` on the already-bokeh'd base; its silhouette may be weaker on blurred strangers, but its mask is the union of silhouette-∩-head-region WITH the coverage ellipse, so head coverage is guaranteed by construction even when segmentation contributes nothing (fail-closed, unchanged).

**Files:**
- Create: `ios/MyClick/Recognition/DepthOfFieldRenderer.swift`
- Test: `ios/MyClickTests/DepthOfFieldRendererTests.swift`

**Interfaces:**
- Consumes: `PersonInstanceMasking.keptUnionMask(in:keptFaceRects:)` (Task 1); `ImageObscuring.obscure(_:blurring:style:quality:)`, `renderObscured(_:from:)` (existing, `ios/MyClick/Recognition/ObscurerSupport.swift`); `FaceRecord` (`isHidden` = obscure, `!isHidden` = kept/sharp).
- Produces (Task 4 relies on these exact names):
  - `protocol DepthOfFieldRendering { func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? }`
  - `struct DepthOfFieldRenderer: DepthOfFieldRendering` with `init(masker:obscurer:)` (defaults: `PersonInstanceMasker()`, `SegmentationObscurer()`) and `static func sceneBlurRadius(forLongestSide:) -> Double`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/DepthOfFieldRendererTests.swift`:

```swift
import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

final class DepthOfFieldRendererTests: XCTestCase {

    // MARK: doubles

    private final class StubMasker: PersonInstanceMasking {
        var mask: CIImage?
        var calls = 0
        init(mask: CIImage?) { self.mask = mask }
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? {
            calls += 1
            return mask
        }
    }

    private final class RecordingObscurer: ImageObscuring {
        var receivedBoxes: [[CGRect]] = []
        var receivedImages: [CGImage] = []
        var result: CGImage?
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            receivedBoxes.append(boxes)
            receivedImages.append(image)
            return result ?? image
        }
    }

    // MARK: fixtures (in-code, per MyClickTests convention — no bundle images)

    /// 64x64 test scene: left half solid red, right half a 4-px black/white checkerboard whose
    /// high frequency makes any blur measurable.
    private func scene() -> CGImage {
        let side = 64
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        for y in stride(from: 0, to: side, by: 4) {
            for x in stride(from: 32, to: side, by: 4) {
                let on = ((x / 4) + (y / 4)) % 2 == 0
                ctx.setFillColor(CGColor(gray: on ? 1 : 0, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        return ctx.makeImage()!
    }

    private func solidGreen(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// RGBA of one pixel, TOP-LEFT-origin coordinates.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y),
                                   width: image.width, height: image.height))
        return data
    }

    private let keptFace = FaceRecord(rect: CGRect(x: 4, y: 4, width: 12, height: 12),
                                      isMatch: true, isHidden: false,
                                      source: "detected", shape: "rect")
    private let strangerFace = FaceRecord(rect: CGRect(x: 40, y: 8, width: 12, height: 12),
                                          isMatch: false, isHidden: true,
                                          source: "detected", shape: "rect")
    /// White over the LEFT half — the "kept subject" region of the test scene.
    private var leftHalfMask: CIImage {
        CIImage(color: CIColor.white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
    }

    // MARK: tests

    func test_keptRegionStaysSharp_backgroundBlurs() throws {
        let img = scene()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: RecordingObscurer())
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace],
                                                style: .mosaic(.square), quality: .develop))
        // Sharp side: a pixel deep inside the mask is (near-)identical to the original.
        let origL = pixel(img, x: 8, y: 32), outL = pixel(out, x: 8, y: 32)
        for c in 0..<3 { XCTAssertEqual(Double(outL[c]), Double(origL[c]), accuracy: 4) }
        // Blurred side: the checkerboard's hard contrast is gone — a pixel that was pure
        // white/black is now a mid grey (well over the tolerance).
        let origR = pixel(img, x: 56, y: 32), outR = pixel(out, x: 56, y: 32)
        XCTAssertGreaterThan(abs(Double(outR[0]) - Double(origR[0])), 40)
    }

    func test_strangerHeads_obscuredAfterSceneBlur() throws {
        let img = scene()
        let recorder = RecordingObscurer()
        let marker = solidGreen(64)
        recorder.result = marker
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: recorder)
        let out = try XCTUnwrap(renderer.render(original: img, faces: [keptFace, strangerFace],
                                                style: .mosaic(.square), quality: .develop))
        // The obscurer's output IS the final image — proof the styled heads composite LAST
        // (PROTOCOL.md section 7.10: the floor can never be diluted by the scene blur).
        XCTAssertEqual(pixel(out, x: 8, y: 32), [0, 255, 0, 255])
        // It received ONLY the stranger (hidden) rects...
        XCTAssertEqual(recorder.receivedBoxes, [[strangerFace.rect]])
        // ...and the image it received was ALREADY scene-blurred (the bokeh ran first).
        let received = try XCTUnwrap(recorder.receivedImages.first)
        let origR = pixel(img, x: 56, y: 32), recR = pixel(received, x: 56, y: 32)
        XCTAssertGreaterThan(abs(Double(recR[0]) - Double(origR[0])), 40)
    }

    func test_noKeptFaces_returnsNil_withoutSegmenting() {
        let masker = StubMasker(mask: leftHalfMask)
        let renderer = DepthOfFieldRenderer(masker: masker, obscurer: RecordingObscurer())
        XCTAssertNil(renderer.render(original: scene(), faces: [strangerFace],
                                     style: .mosaic(.square), quality: .develop))
        XCTAssertEqual(masker.calls, 0)   // nothing to focus on — Vision is not even asked
    }

    func test_maskerFailure_returnsNil_failClosed() {
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: nil), obscurer: recorder)
        XCTAssertNil(renderer.render(original: scene(), faces: [keptFace, strangerFace],
                                     style: .mosaic(.square), quality: .develop))
        XCTAssertTrue(recorder.receivedBoxes.isEmpty)   // no partial render escaped
    }

    func test_noStrangers_skipsTheObscurerPass() throws {
        let recorder = RecordingObscurer()
        let renderer = DepthOfFieldRenderer(masker: StubMasker(mask: leftHalfMask),
                                            obscurer: recorder)
        XCTAssertNotNil(renderer.render(original: scene(), faces: [keptFace],
                                        style: .mosaic(.square), quality: .develop))
        XCTAssertTrue(recorder.receivedBoxes.isEmpty)
    }

    func test_sceneBlurRadius_scalesWithResolution_andFloors() {
        XCTAssertEqual(DepthOfFieldRenderer.sceneBlurRadius(forLongestSide: 4032), 42.0)
        XCTAssertEqual(DepthOfFieldRenderer.sceneBlurRadius(forLongestSide: 64), 12.0)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/DepthOfFieldRendererTests
```
Expected: BUILD FAILS — `cannot find 'DepthOfFieldRenderer' in scope`.

- [ ] **Step 3: Write the implementation**

Create `ios/MyClick/Recognition/DepthOfFieldRenderer.swift`:

```swift
import CoreImage
import CoreGraphics
import Foundation

/// The fake DEPTH-OF-FIELD option renderer (Obscure Styles spec section 4.1 / section 8):
/// recognised (kept) people tack sharp via person-INSTANCE segmentation, everything else melted
/// into a lens-bokeh blur, and STRANGER HEADS additionally rendered at anonymity grade in the
/// photo's obscure style ON TOP of the scene blur — the normative floor of PROTOCOL.md
/// section 7.10 ("any treatment that melts a scene into a lens look additionally renders
/// anonymity-grade obscuring on every stranger head, regardless of the scene blur radius").
/// Compositing the styled heads AFTER the scene blur keeps the style crisp (a mosaic melted into
/// bokeh would read as a smudge again — the spec section 1 failure) and makes the floor
/// STRUCTURAL: the head fill can never be diluted by a gentle bokeh.
///
/// FAIL-CLOSED: any failure — no kept faces, instance segmentation failed, a CoreImage render
/// failure, or the styled-heads pass failing — returns nil, and the caller treats the option as
/// UNAVAILABLE for this photo (nothing rendered, nothing persisted, never a leak).
protocol DepthOfFieldRendering {
    /// Render `original` with the depth-of-field treatment for this face set: faces with
    /// `isHidden == false` anchor the sharp region; faces with `isHidden == true` are the
    /// stranger heads obscured at anonymity grade in `style` on top. nil on any failure.
    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality) -> CGImage?
}

struct DepthOfFieldRenderer: DepthOfFieldRendering {
    let masker: any PersonInstanceMasking
    let obscurer: any ImageObscuring

    init(masker: any PersonInstanceMasking = PersonInstanceMasker(),
         obscurer: any ImageObscuring = SegmentationObscurer()) {
        self.masker = masker
        self.obscurer = obscurer
    }

    /// The scene (bokeh) blur radius, scaled with resolution so a 12 MP still and a small test
    /// image both read as a fast lens: ~42 px on a 4032-px photo, floored at 12. A NAMED tuning
    /// constant: spec section 8 leaves depth-falloff tuning open, and this flat radius is the v1
    /// "accept the impossibility" answer — every kept subject is equally sharp.
    static func sceneBlurRadius(forLongestSide side: Int) -> Double {
        max(12.0, Double(side) / 96.0)
    }

    func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                quality: StyleFill.Quality) -> CGImage? {
        let keptRects = faces.filter { !$0.isHidden }.map(\.rect)
        guard !keptRects.isEmpty else { return nil }   // no recognised subject — nothing to focus on
        guard let mask = masker.keptUnionMask(in: original, keptFaceRects: keptRects) else {
            return nil                                 // segmentation failed — option unavailable
        }
        let extent = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        let base = CIImage(cgImage: original)
        let radius = Self.sceneBlurRadius(forLongestSide: max(original.width, original.height))

        // The lens look: a clamped-extent Gaussian of the whole scene (clamp first so the blur
        // does not darken at the image border, then crop back — the featherOutward recipe).
        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)

        // Soften the subject mask's edge into a short focus ramp. AESTHETIC only — a soft edge on
        // the KEPT subjects is never a privacy hole (strangers' anonymity comes from the styled-
        // heads pass below, not from this mask), so `featherOutward`'s hard-core machinery is
        // deliberately NOT used: DoF wants a symmetric soft ramp, not an outward-only coverage
        // ramp. The mask arrives full-extent from the masker; clamp-blur-crop keeps it so.
        let feathered = mask.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: min(24.0, radius / 2)])
            .cropped(to: extent)

        // Sharp subjects over the blurred scene — the same CIBlendWithMask composite the existing
        // obscurers use (white mask = foreground/sharp). Rendered through the shared heap-copy
        // helper so the burst-memory IOSurface discipline is inherited.
        let composite = base.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurred,
            kCIInputMaskImageKey: feathered,
        ])
        guard let dofBase = renderObscured(composite, from: extent) else { return nil }

        // PROTOCOL.md section 7.10 floor: stranger heads at anonymity grade, composited AFTER the
        // scene blur. The obscurer segments the already-bokeh'd base — acceptable because its head
        // mask unions the coverage ellipse, so head coverage holds even if the blurred silhouette
        // contributes nothing (fail-closed by construction, unchanged).
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard !hiddenRects.isEmpty else { return dofBase }
        return obscurer.obscure(dofBase, blurring: hiddenRects, style: style, quality: quality)
    }
}
```

- [ ] **Step 4: Run the test to verify it passes**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/DepthOfFieldRendererTests
```
Expected: TEST SUCCEEDED — 6 tests pass.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Recognition/DepthOfFieldRenderer.swift ios/MyClickTests/DepthOfFieldRendererTests.swift
git commit -m "feat(dof): DepthOfFieldRenderer — bokeh composite with the 7.10 stranger-head floor on top"
```

---

### Task 3: Per-photo DoF persistence (sidecar flag)

The DoF flag rides the encrypted per-item sidecar exactly like `styleToken` (optional, legacy-tolerant, privacy-inert — a look, not a person), so the option survives relaunch and the develop-time provenance stamp can read it (Task 6).

**Files:**
- Modify: `ios/MyClick/Store/Pocket/PocketJournal.swift` (the `PocketRecord` struct)
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (`update`, `loadAll`, `PocketItem`)
- Modify: `ios/MyClick/Review/LightTable/LightTableFrame.swift`
- Test: `ios/MyClickTests/LightTable/PocketDoFPersistenceTests.swift` (new)

**Interfaces:**
- Consumes: existing `PocketRecord` / `PocketItem` / `LightTableFrame` / `EncryptedPocketStore.update(_:render:faces:styleToken:)`.
- Produces (Tasks 4-6 rely on these exact names): `PocketRecord.dof: Bool?`, `PocketItem.dof: Bool`, `LightTableFrame.dofApplied: Bool`, `EncryptedPocketStore.update(_ id: UUID, render: CGImage, faces: [FaceRecord], styleToken: String? = nil, dof: Bool? = nil)`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/PocketDoFPersistenceTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class PocketDoFPersistenceTests: XCTestCase {
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUp() {
        super.setUp()
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-dof-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: storeDir)
        super.tearDown()
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    func test_freshCapture_defaultsDoFOff() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let img = blank(32)
        let id = try store.putUndecided(original: img, render: img, faces: [])
        let item = try XCTUnwrap(store.loadAll().first { $0.id == id })
        XCTAssertFalse(item.dof)
        XCTAssertFalse(LightTableFrame(item).dofApplied)
    }

    func test_update_setsKeeps_andClearsDoF() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let img = blank(32)
        let id = try store.putUndecided(original: img, render: img, faces: [])
        try store.update(id, render: img, faces: [], dof: true)
        XCTAssertTrue(try XCTUnwrap(store.loadAll().first { $0.id == id }).dof)
        // A later update that does NOT mention dof leaves it unchanged (the styleToken rule).
        try store.update(id, render: img, faces: [])
        XCTAssertTrue(try XCTUnwrap(store.loadAll().first { $0.id == id }).dof)
        try store.update(id, render: img, faces: [], dof: false)
        XCTAssertFalse(try XCTUnwrap(store.loadAll().first { $0.id == id }).dof)
    }

    /// A pre-DoF sidecar (no "dof" key) must decode cleanly with the flag absent.
    func test_legacyRecord_decodesWithDoFAbsent() throws {
        let json = """
        {"id":"\(UUID().uuidString)","state":"undecided","createdAt":0,"savedToPhotos":false,\
        "wrappedContentKey":"","originalBlob":"a","renderBlob":"b","faces":[]}
        """
        let record = try JSONDecoder().decode(PocketRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.dof)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/PocketDoFPersistenceTests
```
Expected: BUILD FAILS — `value of type 'PocketItem' has no member 'dof'` (and siblings).

- [ ] **Step 3: Write the implementation (four small edits)**

**(a)** In `ios/MyClick/Store/Pocket/PocketJournal.swift`, inside `struct PocketRecord`, directly AFTER the `styleToken` property (anchor: `var styleToken: String? = nil`), add:

```swift
    /// Whether the CURRENT render blob was rendered with the fake DEPTH-OF-FIELD option (Obscure
    /// Styles spec section 4.1) — a per-photo OPTION, never a default, never cascaded. The source
    /// of the provenance stamp's `dof` and of the session's per-photo DoF set across relaunches.
    /// OPTIONAL so legacy sidecars decode cleanly: nil is a pre-DoF record (option off).
    /// Privacy-inert (a look, not a person), riding inside the already-encrypted sidecar.
    var dof: Bool? = nil
```

**(b)** In `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`:

Replace the `update` signature and its styleToken line (anchor: `func update(_ id: UUID, render: CGImage, faces: [FaceRecord], styleToken: String? = nil) throws {`):

```swift
    func update(_ id: UUID, render: CGImage, faces: [FaceRecord], styleToken: String? = nil,
                dof: Bool? = nil) throws {
```

and after the line `if let styleToken { record.styleToken = styleToken }   // nil = leave the recorded style unchanged` add:

```swift
        if let dof { record.dof = dof }                        // nil = leave the recorded option unchanged
```

In `loadAll()`, extend the `PocketItem` construction (anchor: `styleToken: record.styleToken)`) to:

```swift
                return PocketItem(id: record.id, thumbnail: thumbnail, state: record.state,
                                  createdAt: record.createdAt, faces: record.faces,
                                  displayOrder: record.effectiveOrder, clickRefs: record.clickRefs,
                                  styleToken: record.styleToken, dof: record.dof ?? false)
```

In `struct PocketItem` (bottom of the same file), directly AFTER `var styleToken: String? = nil`, add:

```swift
    /// Whether the persisted render carries the DEPTH-OF-FIELD option (nil-safe surfaced from the
    /// sidecar's `dof`), so the session seeds its per-photo DoF set across relaunches.
    var dof: Bool = false
```

**(c)** In `ios/MyClick/Review/LightTable/LightTableFrame.swift`, inside `struct LightTableFrame`, directly AFTER `var styleToken: String?`, add:

```swift
    /// Whether the persisted render carries the DEPTH-OF-FIELD option (spec section 4.1).
    /// Surfaced from the sidecar so the session's per-photo DoF set survives a relaunch;
    /// patched by `applyFaceFix` when the option flips.
    var dofApplied: Bool
```

In `init(_ item: PocketItem)`, extend the assignment line `styleToken = item.styleToken` to:

```swift
        styleToken = item.styleToken
        dofApplied = item.dof
```

In the `#if DEBUG` memberwise init, after `self.styleToken = nil` add:

```swift
        self.dofApplied = false
```

**(d)** No change to `putUndecided` — a fresh capture is never DoF (`dof` stays nil until the option is applied).

- [ ] **Step 4: Run the test to verify it passes**

```
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/PocketDoFPersistenceTests
```
Expected: TEST SUCCEEDED — 3 tests pass. Also run `-only-testing:MyClickTests/LightTableSessionStyleTests` to confirm no regression (the `update` default keeps every existing caller compiling).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Store/Pocket/PocketJournal.swift ios/MyClick/Store/Pocket/EncryptedPocketStore.swift \
  ios/MyClick/Review/LightTable/LightTableFrame.swift ios/MyClickTests/LightTable/PocketDoFPersistenceTests.swift
git commit -m "feat(dof): per-photo DoF flag on the encrypted sidecar (PocketRecord/PocketItem/LightTableFrame)"
```

---

### Task 4: LightTableSession DoF state + the ONE render router

`setDepthOfField` is a sibling of `setStyleOverride` — same decrypt-original / re-render / `applyFaceFix` / pin-the-map shape, same fail-closed discipline. Additionally, EVERY existing mutator's re-obscure call is replaced by one shared router, `rerender(original:faces:style:for:)`, that goes through the DoF renderer when the photo's option is ON — so a restyle, manual mask, blur toggle, or identify on a DoF photo re-renders WITH the lens look instead of silently dropping it.

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableSession.swift`
- Test: `ios/MyClickTests/LightTable/LightTableSessionDoFTests.swift` (new)

**Interfaces:**
- Consumes: `DepthOfFieldRendering` (Task 2), `EncryptedPocketStore.update(... dof:)` + `LightTableFrame.dofApplied` (Task 3), `FaceBridge` (existing).
- Produces (Task 5 relies on these exact names): `LightTableSession.isDepthOfField(_ id: UUID) -> Bool`, `setDepthOfField(_ on: Bool, for id: UUID) -> Bool` (`@discardableResult`), `rerender(original:faces:style:for:) -> CGImage?` (internal, for the loupe editor), `init(... dofRenderer: any DepthOfFieldRendering = DepthOfFieldRenderer(), ...)`, `applyFaceFix(id:render:faces:styleToken:dof:)`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/LightTableSessionDoFTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class LightTableSessionDoFTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    private final class RecordingObscurer: ImageObscuring {
        var seenStyles: [ObscureStyle] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenStyles.append(style)
            return image
        }
    }

    private final class RecordingDoFRenderer: DepthOfFieldRendering {
        var seenStyles: [ObscureStyle] = []
        var result: CGImage?
        func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                    quality: StyleFill.Quality) -> CGImage? {
            seenStyles.append(style)
            return result
        }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableSessionDoFTests")
        defaults.removePersistentDomain(forName: "LightTableSessionDoFTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-dof-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableSessionDoFTests")
        try? FileManager.default.removeItem(at: storeDir)
        super.tearDown()
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private let keptRect = CGRect(x: 5, y: 5, width: 16, height: 16)

    private func makeSession(obscurer: RecordingObscurer, dof: RecordingDoFRenderer)
        throws -> (LightTableSession, EncryptedPocketStore, UUID) {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let img = blank(64)
        let kept = FaceRecord(rect: keptRect, isMatch: true, isHidden: false,
                              source: "detected", shape: "rect", name: "Mia")
        let stranger = FaceRecord(rect: CGRect(x: 30, y: 10, width: 14, height: 14),
                                  isMatch: false, isHidden: true, source: "detected", shape: "rect")
        let id = try store.putUndecided(original: img, render: img, faces: [kept, stranger])
        let session = LightTableSession(store: store, obscurer: obscurer, dofRenderer: dof,
                                        defaults: defaults)
        try session.load()
        return (session, store, id)
    }

    func test_setDepthOfField_on_rendersViaDoFRenderer_andPersists() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, store, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.isDepthOfField(id))
        XCTAssertEqual(dof.seenStyles, [.mosaic(.square)])   // rendered in the effective style
        XCTAssertTrue(obscurer.seenStyles.isEmpty)           // the plain path was NOT used
        // Persisted: a FRESH session over the same store sees the flag (survives relaunch).
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                         dofRenderer: RecordingDoFRenderer(), defaults: defaults)
        try session2.load()
        XCTAssertTrue(session2.isDepthOfField(id))
    }

    func test_setDepthOfField_unavailable_failsClosed() throws {
        let dof = RecordingDoFRenderer()
        let (session, store, id) = try makeSession(obscurer: RecordingObscurer(), dof: dof)
        dof.result = nil   // segmentation refused — the renderer returns nil
        XCTAssertFalse(session.setDepthOfField(true, for: id))
        XCTAssertFalse(session.isDepthOfField(id))
        XCTAssertEqual(session.lastError, "Depth of field isn't available for this photo.")
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                         dofRenderer: RecordingDoFRenderer(), defaults: defaults)
        try session2.load()
        XCTAssertFalse(session2.isDepthOfField(id))          // nothing was persisted
    }

    func test_styleOverride_onADoFPhoto_reRendersThroughTheDoFRenderer() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, _, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.setStyleOverride(.painterly(.dots), for: id))
        XCTAssertEqual(dof.seenStyles, [.mosaic(.square), .painterly(.dots)])
        XCTAssertTrue(obscurer.seenStyles.isEmpty)           // the restyle kept the lens look
        XCTAssertTrue(session.isDepthOfField(id))
        XCTAssertEqual(session.effectiveStyle(for: id), .painterly(.dots))
    }

    func test_setDepthOfField_off_returnsToThePlainRender() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, store, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.setDepthOfField(false, for: id))
        XCTAssertEqual(obscurer.seenStyles.count, 1)         // the OFF re-render used the plain path
        XCTAssertFalse(session.isDepthOfField(id))
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                         dofRenderer: RecordingDoFRenderer(), defaults: defaults)
        try session2.load()
        XCTAssertFalse(session2.isDepthOfField(id))
    }

    func test_faceEdit_onADoFPhoto_preservesTheLensLook() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, _, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        // Blur the kept face on the strip (AH34a) — the re-render must go through the DoF renderer.
        XCTAssertTrue(session.setDetectedFaceHidden(true, faceRect: keptRect, on: id))
        XCTAssertEqual(dof.seenStyles.count, 2)
        XCTAssertTrue(obscurer.seenStyles.isEmpty)
    }

    func test_togglingToTheSameState_isANoop() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, _, id) = try makeSession(obscurer: obscurer, dof: dof)
        XCTAssertTrue(session.setDepthOfField(false, for: id))   // already off — trivially true
        XCTAssertTrue(dof.seenStyles.isEmpty)
        XCTAssertTrue(obscurer.seenStyles.isEmpty)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/LightTableSessionDoFTests
```
Expected: BUILD FAILS — `extra argument 'dofRenderer' in call` / `no member 'setDepthOfField'`.

- [ ] **Step 3: Write the implementation (edits in `ios/MyClick/Review/LightTable/LightTableSession.swift`)**

**(a) State.** Directly AFTER the `styleOverrides` property (anchor: `@Published private(set) var styleOverrides: [UUID: ObscureStyle] = [:]`), add:

```swift
    /// PER-PHOTO depth-of-field OPTION (Obscure Styles spec section 4.1 — an OPTION, never a
    /// style: a deliberate per-photo act, never a default, never cascaded, spec section 2).
    /// Seeded from each frame's persisted sidecar flag on `load()`, flipped by the pill's DoF
    /// toggle via `setDepthOfField`. A photo in this set has its persisted render produced by the
    /// DoF renderer. Pre-develop only by construction: develop removes the frame from the table,
    /// and the persisted render IS what develops — develop locks it.
    @Published private(set) var dofPhotos: Set<UUID> = []
```

**(b) Collaborator.** After `private let obscurer: any ImageObscuring` (anchor: the property declared above `private let manualCapture: ManualFaceCapture`), add:

```swift
    /// The depth-of-field renderer the router below uses for photos whose option is ON — the SAME
    /// seam pattern as `obscurer`, injectable for tests; production default is the real renderer.
    private let dofRenderer: any DepthOfFieldRendering
```

Extend `init` — new signature and one assignment (anchor: the existing `init(store:correction:rosterMembers:obscurer:manualCapture:defaults:)`):

```swift
    init(store: EncryptedPocketStore,
         correction: (any FaceCorrecting)? = nil,
         rosterMembers: @escaping () -> [(id: UUID, name: String)] = { [] },
         obscurer: any ImageObscuring = SegmentationObscurer(),
         dofRenderer: any DepthOfFieldRendering = DepthOfFieldRenderer(),
         manualCapture: ManualFaceCapture = ManualFaceCapture(),
         defaults: UserDefaults = .standard) {
```

and inside the body, after `self.obscurer = obscurer`:

```swift
        self.dofRenderer = dofRenderer
```

**(c) Seeding.** In `load()`, directly AFTER the `styleOverrides = Dictionary(...)` seeding block, add:

```swift
        // Seed the per-photo DoF set from the persisted sidecar flags (spec section 4.1), so the
        // option — and the exact treatment every existing render carries — survives a relaunch.
        dofPhotos = Set(frames.filter(\.dofApplied).map(\.id))
```

**(d) `applyFaceFix` gains the flag.** Replace the signature and the `store.update` call, and patch the frame (anchor: `func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace], styleToken: String? = nil) throws {`):

```swift
    func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace], styleToken: String? = nil,
                      dof: Bool? = nil) throws {
```

```swift
        try store.update(id, render: render, faces: records,
                         styleToken: styleToken ?? effectiveStyle(for: id).token,
                         dof: dof)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].thumbnail = EncryptedPocketStore.thumbnail(of: render)
            frames[i].faces = records
            if let dof { frames[i].dofApplied = dof }
            if frames[i].render != nil { frames[i].render = render }
        }
```

**(e) The router + the option API.** Directly AFTER `effectiveStyle(for:)` (anchor: the `// MARK: - Per-photo obscure style` section), add:

```swift
    // MARK: - Per-photo depth-of-field option (Obscure Styles spec section 4.1)

    /// Whether this photo currently renders with the fake depth-of-field option.
    func isDepthOfField(_ id: UUID) -> Bool { dofPhotos.contains(id) }

    /// THE ONE RENDER ROUTER every Light Table edit path uses (style override, manual mask, blur
    /// toggle, identify — and the loupe editor via this internal entry): routes through the DoF
    /// renderer when the photo's depth-of-field option is ON, else the plain obscurer — so a face
    /// edit or restyle can never silently drop (or gain) the lens look. nil = fail-closed: the
    /// caller changes and persists NOTHING.
    func rerender(original: CGImage, faces: [ReviewFace], style: ObscureStyle,
                  for id: UUID) -> CGImage? {
        rerender(original: original, faces: faces, style: style, dof: isDepthOfField(id))
    }

    private func rerender(original: CGImage, faces: [ReviewFace], style: ObscureStyle,
                          dof: Bool) -> CGImage? {
        if dof {
            return dofRenderer.render(original: original, faces: faces.map(FaceBridge.record),
                                      style: style, quality: .develop)
        }
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        return obscurer.obscure(original, blurring: hiddenRects, style: style, quality: .develop)
    }

    /// Turn the fake depth-of-field OPTION on/off for ONE photo (spec section 4.1): decrypt the
    /// original, re-render (DoF renderer on; plain obscurer off) with the SAME face set, persist
    /// render + flag, and pin the set. A deliberate per-photo act — never a default, never
    /// cascaded (spec section 2). Lossless up to the leak boundary: the encrypted original is
    /// untouched, so the option flips freely pre-develop; develop locks it. FAIL-CLOSED end to
    /// end: any failure changes + persists NOTHING and surfaces `lastError` — in particular a
    /// photo the instance segmenter cannot resolve simply REFUSES the option; it never ships an
    /// under-blurred or leaky render. Returns true on a successful persist (or a same-state no-op).
    @discardableResult
    func setDepthOfField(_ on: Bool, for id: UUID) -> Bool {
        guard frames.contains(where: { $0.id == id }) else { return false }
        guard on != isDepthOfField(id) else { return true }
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't re-render that photo. Nothing was changed."
            print("[LightTable] dof: could not decrypt original for \(id): \(error). No change.")
            return false
        }
        let faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        guard let render = rerender(original: original, faces: faces,
                                    style: effectiveStyle(for: id), dof: on) else {
            lastError = on ? "Depth of field isn't available for this photo."
                           : "Couldn't re-render that photo. Nothing was changed."
            print("[LightTable] dof: re-render failed for \(id) (on=\(on)). No change (fail-closed).")
            return false
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces, dof: on)
            if on { dofPhotos.insert(id) } else { dofPhotos.remove(id) }
            return true
        } catch {
            lastError = "Couldn't save that change. Nothing was changed."
            print("[LightTable] dof: persist failed for \(id): \(error). No change persisted.")
            return false
        }
    }
```

**(f) Route the FOUR existing mutators through the router.** In each of `setStyleOverride`, `placeManualMask`, `setDetectedFaceHidden`, and `identifyDetectedFace`, replace the two-line re-obscure (anchor pattern, identical in all four):

```swift
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: <STYLE ARG>, quality: .develop) else {
```

with the single router call (keep each site's existing style argument and its existing `else` body unchanged):

- in `setStyleOverride`: `guard let render = rerender(original: original, faces: faces, style: effective, for: id) else {`
- in `placeManualMask`: `guard let render = rerender(original: original, faces: faces, style: effectiveStyle(for: id), for: id) else {`
- in `setDetectedFaceHidden`: `guard let render = rerender(original: original, faces: faces, style: effectiveStyle(for: id), for: id) else {`
- in `identifyDetectedFace`: `guard let render = rerender(original: original, faces: faces, style: effectiveStyle(for: id), for: id) else {`

- [ ] **Step 4: Run the tests to verify they pass (new + the style regression suite)**

```
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/LightTableSessionDoFTests \
  -only-testing:MyClickTests/LightTableSessionStyleTests \
  -only-testing:MyClickTests/LightTableSessionTests
```
Expected: TEST SUCCEEDED — 6 new tests pass, zero regressions in the existing session suites.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableSession.swift ios/MyClickTests/LightTable/LightTableSessionDoFTests.swift
git commit -m "feat(dof): session per-photo DoF state + the one render router every edit path uses"
```

---

### Task 5: Pill toggle + surface wiring (loupe editor, lens key)

The DoF action lives on the floating Action Toolbar as an icon-only toggle, blue when active — spec §4: "Depth-of-field and Remove sit alongside it [Styles] as icon-only toggles, per app convention". No new haptic code: every bar-toggle tap already fires `Haptics.tap()` via `FloatingToolPill.handleBarToggle`, identical to the Styles toggle. Availability is NOT pre-gated (it cannot be known without running segmentation): a refused photo surfaces the session's `lastError` banner and the toggle stays off — fail loud, honest about limits.

**Lens + seal integration facts (why this task is small):** `DestinationRender.resolve` and `StreamSharedCopy.build` both take the REVIEWED render as their base and re-blur consent on top — so a DoF'd photo's destination copies inherit the lens look automatically, and the sealed bytes equal what the lens shows. A consent-re-blurred recognised member in a destination copy gets an anonymity-grade styled head over the DoF base (their body stays sharp — a minor optical oddity, not a privacy issue: the identity floor is head-based throughout, PROTOCOL.md §7.10/§7.11). The one structural addition is `DestinationLensEngine.Key.dofApplied`: the key's covenant is "fingerprints EVERYTHING the pixels depend on", and while the `sourceFingerprint` (the reviewed `CGImage`'s object identity, reminted on every `applyFaceFix`) already invalidates in practice, the explicit field makes DoF-cache-correctness a stated invariant rather than a side effect.

**Files:**
- Modify: `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift`
- Modify: `ios/MyClick/Review/LightTable/LightTableView.swift` (ACTIVE-EDIT CAUTION — anchor on code, re-read before editing)
- Modify: `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift`
- Modify: `ios/MyClick/Review/LightTable/Publish/DestinationLensEngine.swift`
- Test: `ios/MyClickTests/LightTable/DepthOfFieldWiringTests.swift` (new)

**Interfaces:**
- Consumes: `LightTableSession.isDepthOfField` / `setDepthOfField` / `rerender(original:faces:style:for:)` (Task 4); `LightTableFrame.dofApplied` (Task 3); existing `ToggleSpec` / `PillTool.toggle(spec:isOn:activate:)` / `styleTargetFrameID` / `DestinationLensEngine.Key` / `DestinationRender`.
- Produces: `ToggleSpec.depthOfField`; `DestinationLensEngine.Key.init(... dofApplied: Bool = false)`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/DepthOfFieldWiringTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class DepthOfFieldWiringTests: XCTestCase {

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// The catalogue entry: icon-only aperture toggle, blue when active (spec section 4 — an
    /// option toggle alongside Styles), one glyph for both states (camera.aperture has no .fill
    /// variant; the accent fill carries the state).
    func test_toggleSpec_isAnAccentedOptionToggle() {
        let spec = ToggleSpec.depthOfField
        XCTAssertEqual(spec.id, "depthOfField")
        XCTAssertEqual(spec.name, "Depth of field")
        XCTAssertTrue(spec.accentWhenOn)
        XCTAssertEqual(spec.glyph(on: true), "camera.aperture")
        XCTAssertEqual(spec.glyph(on: false), "camera.aperture")
        XCTAssertEqual(spec.meaning(on: true), "Background melted — your people stay sharp")
        XCTAssertEqual(spec.meaning(on: false), "Depth of field off")
    }

    /// The lens cache key fingerprints the DoF state: flipping the option for the same
    /// (photo, destination, style, faces, consent, source) MUST mint a different key, so a
    /// pre-DoF cached render can never be presented for the DoF selection (or vice versa).
    @MainActor
    func test_lensKey_distinguishesDoF() {
        let img = blank(8)
        let pid = UUID(), did = UUID()
        let a = DestinationLensEngine.Key(photoID: pid, destinationID: did,
                                          style: .mosaic(.square), faces: [], distribute: [:],
                                          reviewed: img, dofApplied: false)
        let b = DestinationLensEngine.Key(photoID: pid, destinationID: did,
                                          style: .mosaic(.square), faces: [], distribute: [:],
                                          reviewed: img, dofApplied: true)
        XCTAssertNotEqual(a, b)
    }

    /// The destination resolve builds on the REVIEWED render (the DoF'd pixels when the option is
    /// on) and re-blurs on top — pin that the resolver hands the reviewed image itself to the
    /// obscurer as the base, which is what makes lens + seal inherit DoF automatically.
    func test_destinationResolve_buildsOnTheReviewedBase() throws {
        final class RecordingObscurer: ImageObscuring {
            var received: [CGImage] = []
            func obscure(_ image: CGImage, blurring boxes: [CGRect],
                         style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
                received.append(image)
                return image
            }
        }
        let reviewed = blank(16)
        let recorder = RecordingObscurer()
        // A recognised face with NO consent entry -> fail-closed re-blur -> the obscurer runs.
        let face = FaceRecord(rect: CGRect(x: 2, y: 2, width: 6, height: 6),
                              isMatch: true, isHidden: false, source: "detected", shape: "rect",
                              name: "Mia", personID: UUID())
        let result = DestinationRender(obscurer: recorder).resolve(
            reviewed: reviewed, faces: [face], distributeByPerson: [:],
            style: .mosaic(.square), quality: .develop)
        XCTAssertNotNil(result)
        XCTAssertTrue(recorder.received.first === reviewed)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/DepthOfFieldWiringTests
```
Expected: BUILD FAILS — `type 'ToggleSpec' has no member 'depthOfField'` / `extra argument 'dofApplied'`.

- [ ] **Step 3: Write the implementation (four edits)**

**(a) The catalogue entry.** In `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift`, directly AFTER the `static let styles = ToggleSpec(...)` entry, add:

```swift
    /// The Light Table DEPTH-OF-FIELD option toggle (Obscure Styles spec section 4.1). A
    /// deliberate PER-PHOTO OPTION — never a default, never cascaded (spec section 2): ON
    /// re-renders THIS photo with recognised people tack sharp over a lens-bokeh scene; stranger
    /// heads keep anonymity-grade obscuring regardless (PROTOCOL.md section 7.10). Blue when ON
    /// (`accentWhenOn`) — an option-active accent alongside Styles' panel-open accent, per the
    /// spec's "icon-only toggles alongside the Styles button". `camera.aperture` has no filled
    /// variant, so one glyph serves both states and the accent fill carries the state.
    static let depthOfField = ToggleSpec(
        id: "depthOfField",
        name: "Depth of field",
        onGlyph: "camera.aperture",
        offGlyph: "camera.aperture",
        onMeaning: "Background melted — your people stay sharp",
        offMeaning: "Depth of field off",
        accentWhenOn: true)
```

**(b) The pill wiring.** In `ios/MyClick/Review/LightTable/LightTableView.swift`, inside `lightTableTools(for:)`, directly AFTER the Styles toggle entry (anchor — do NOT rely on line numbers, this file is under active edit):

```swift
                PillTool.toggle(spec: .styles,
                                isOn: { stylesRackOpen },
                                activate: { stylesRackOpen.toggle() }),
```

add:

```swift
                // DEPTH-OF-FIELD (Obscure Styles spec section 4.1) — a per-photo OPTION, never a
                // default, never cascaded: recognised people tack sharp, the rest melts to bokeh,
                // stranger heads keep the anonymity floor (PROTOCOL.md section 7.10). Acts on the
                // CURRENT photo (the same target the style rack edits); blue while that photo's
                // option is ON. A photo the segmenter cannot resolve REFUSES the toggle — the
                // session surfaces the honest banner and nothing changes (fail-closed).
                PillTool.toggle(spec: .depthOfField,
                                isOn: { styleTargetFrameID.map { session.isDepthOfField($0) } ?? false },
                                activate: {
                                    guard let id = styleTargetFrameID else { return }
                                    _ = session.setDepthOfField(!session.isDepthOfField(id), for: id)
                                }),
```

**(c) The loupe editor routes through the session router** so a face-fix in the loupe never drops the lens look. In `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift`:

Add one `@State` next to the existing display-cache keys (anchor: the `displayStyleToken` state declaration near `displayBlurKey`):

```swift
    /// The DoF state the current `display` was rendered under — the third display-cache key
    /// (alongside `displayBlurKey` + `displayStyleToken`), so the pill's DoF toggle re-renders
    /// the open loupe instead of leaving a stale non-DoF (or stale DoF) preview.
    @State private var displayDoFKey = false
```

Replace the body of `refreshDisplay()` (anchor: `private func refreshDisplay() {`):

```swift
    private func refreshDisplay() {
        guard let original else { return }
        let rects = blurRects
        let styleToken = session.effectiveStyle(for: frame.id).token
        let dof = session.isDepthOfField(frame.id)
        guard rects != displayBlurKey || styleToken != displayStyleToken
                || dof != displayDoFKey || display == nil else { return }
        #if DEBUG
        // LANE A rig hook (issue #153 item 14): count the REAL heavy renders — past the change-key
        // guard, so a no-op skip does not tick.
        ObscureInvocationCounter.record()
        #endif
        // Route through the session's ONE render router (Obscure Styles spec section 4.1): a DoF
        // photo re-renders WITH the lens look; a plain photo takes the plain obscurer path.
        if let out = session.rerender(original: original, faces: editFaces,
                                      style: session.effectiveStyle(for: frame.id), for: frame.id) {
            display = out
            displayBlurKey = rects
            displayStyleToken = styleToken
            displayDoFKey = dof
        } else {
            print("[LightTable] inspect: re-obscure failed for \(frame.id) — keeping the previous render.")
        }
    }
```

Replace the re-obscure inside `persistIfChanged(for:)` (anchor: `private func persistIfChanged(for target: LightTableFrame) {`) — the `guard let finalRender = obscurer.obscure(...)` becomes:

```swift
        guard let finalRender = session.rerender(original: original, faces: editFaces,
                                                 style: session.effectiveStyle(for: target.id),
                                                 for: target.id) else {
            print("[LightTable] inspect: final re-obscure failed for \(target.id) — face-fix NOT persisted.")
            return
        }
```

(The editor's own `private let obscurer` remains for its other uses; do not remove it.)

**(d) The lens cache key.** In `ios/MyClick/Review/LightTable/Publish/DestinationLensEngine.swift`, inside `struct Key`, after the `sourceFingerprint` property add:

```swift
        /// Whether the reviewed source carries the depth-of-field option. The reviewed image's
        /// object identity (`sourceFingerprint`) already changes on every DoF re-render, but the
        /// key's covenant is to fingerprint EVERY input the pixels depend on EXPLICITLY — a
        /// pre-DoF cached render must be structurally unaddressable for a DoF selection.
        let dofApplied: Bool
```

and extend the init (default keeps every existing caller and test compiling):

```swift
        init(photoID: UUID, destinationID: UUID, style: ObscureStyle,
             faces: [FaceRecord], distribute: [PersonID: Bool], reviewed: CGImage,
             dofApplied: Bool = false) {
```

with, in the init body:

```swift
            self.dofApplied = dofApplied
```

Then in `ios/MyClick/Review/LightTable/LightTableView.swift`, find the ONE `DestinationLensEngine.Key(` construction (inside `LensedCentrePicture`, anchor: `DestinationLensEngine.Key(photoID: frame.id, destinationID: destination,`) and add the argument:

```swift
                                         dofApplied: frame.dofApplied)
```

(append after the existing `reviewed:` argument, keeping the others unchanged).

- [ ] **Step 4: Run the tests to verify they pass (new + lens engine regressions)**

```
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/DepthOfFieldWiringTests \
  -only-testing:MyClickTests/DestinationLensEngineTests
```
Expected: TEST SUCCEEDED. (If `DestinationLensEngineTests` does not exist under that name, run the full `MyClickTests` suite instead — the Key default argument must not break any existing construction.)

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift ios/MyClick/Review/LightTable/LightTableView.swift \
  ios/MyClick/Review/LightTable/LightTableInspectEditor.swift \
  ios/MyClick/Review/LightTable/Publish/DestinationLensEngine.swift \
  ios/MyClickTests/LightTable/DepthOfFieldWiringTests.swift
git commit -m "feat(dof): aperture pill toggle, loupe-editor routing, dof on the lens cache key"
```

---

### Task 6: Provenance vocabulary (`dof`)

Spec §10 ripple 1, owned by this feature per the repo rule (*the triggering feature ships its own protocol/brand updates*): the stamp's obscuring vocabulary gains the option. ADR-0014's additive-field pattern applies — `ProvenanceStamp`'s own doc comment says adding an optional field does NOT bump the schema version. Wire form: a `"dof": true` key present ONLY when the option is on; absent means off — so every pre-DoF stamp, golden token, and downstream reader is untouched. No PROTOCOL.md change (the §7.10 floor already exists; the stamp is app-domain metadata per ADR-0014). No brand/"what we store" change (no new data classes; on-device only).

**Files:**
- Modify: `ios/MyClick/Provenance/ProvenanceStamp.swift`
- Modify: `ios/MyClick/Settings/ProvenanceReportView.swift`
- Test: `ios/MyClickTests/Provenance/ProvenanceStampTests.swift` (append new tests)

**Interfaces:**
- Consumes: `PocketRecord.dof` (Task 3).
- Produces: `ProvenanceStamp.dof: Bool` (init parameter `dof: Bool = false`, LAST in the parameter list so every existing labeled call site compiles unchanged).

- [ ] **Step 1: Write the failing tests**

Append to `ios/MyClickTests/Provenance/ProvenanceStampTests.swift` (inside the existing test class):

```swift
    // MARK: depth-of-field vocabulary (Obscure Styles spec section 10 ripple 1)

    /// `dof` round-trips when on; an absent key (every pre-DoF stamp) decodes as off.
    func test_dof_roundTrips_andAbsentKeyDecodesOff() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 1, obscured: 2,
                                    timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                                    appVersion: "test", dof: true)
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertTrue(decoded.dof)
        let legacy = try XCTUnwrap(ProvenanceStamp(token:
            #"{"v":1,"mode":"c","kept":0,"obscured":0,"ts":"2026-07-08T00:00:00Z","app":"x"}"#))
        XCTAssertFalse(legacy.dof)
    }

    /// The key is OMITTED when the option is off — pre-DoF readers and golden tokens see an
    /// unchanged schema (the ADR-0014 additive-field pattern; no schema-version bump).
    func test_encode_omitsDoFKeyWhenOff() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 0, obscured: 0, timestamp: Date(), appVersion: "test")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(stamp.encode().utf8)) as? [String: Any])
        XCTAssertNil(obj["dof"])
    }

    /// Develop-time assembly reads the sidecar flag (nil-safe: a legacy record stamps off).
    func test_fromRecord_readsTheDoFFlag() {
        let record = PocketRecord(id: UUID(), state: .stamped, createdAt: Date(), decidedAt: nil,
                                  savedToPhotos: false, wrappedContentKey: Data(),
                                  originalBlob: "o", renderBlob: "r", thumbnailBlob: nil,
                                  faces: [], displayOrder: nil, mode: "c", clickRefs: nil,
                                  styleToken: "mosaic.square", dof: true)
        XCTAssertTrue(ProvenanceStamp.from(record: record, appVersion: "x").dof)
        var legacy = record
        legacy.dof = nil
        XCTAssertFalse(ProvenanceStamp.from(record: legacy, appVersion: "x").dof)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

```
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ProvenanceStampTests
```
Expected: BUILD FAILS — `extra argument 'dof' in call` / `value of type 'ProvenanceStamp' has no member 'dof'`.

- [ ] **Step 3: Write the implementation**

In `ios/MyClick/Provenance/ProvenanceStamp.swift`:

**(a)** After the `appVersion` property (anchor: `let appVersion: String`), add:

```swift
    /// Whether the fake DEPTH-OF-FIELD option was applied to this render (Obscure Styles spec
    /// section 4.1 — a per-photo option, never a style; the style vocabulary in `style` stays
    /// unambiguous). Encoded as a `"dof": true` key ONLY when on; absent = off, so pre-DoF stamps
    /// and readers are untouched (the additive-field pattern — no schema bump). Identity-free:
    /// a look, not a person.
    let dof: Bool
```

**(b)** Extend the init — new LAST parameter and assignment:

```swift
    init(schemaVersion: Int = currentSchemaVersion, mode: Mode,
         style: String = ProvenanceStamp.legacyStyleToken, clickIDs: [UUID],
         kept: Int, obscured: Int, timestamp: Date, appVersion: String, dof: Bool = false) {
```

and inside the body, after `self.appVersion = appVersion`:

```swift
        self.dof = dof
```

**(c)** In `encode()`, make the object mutable and add the conditional key — replace `let obj: [String: Any] = [` with `var obj: [String: Any] = [` and, directly after the closing `]` of the dictionary literal, add:

```swift
        if dof { obj["dof"] = true }   // present ONLY when on — absent = off (additive field)
```

**(d)** In `init?(token:)`, before the final `self.init(...)`, add:

```swift
        // Absent on every pre-DoF stamp -> off. Additive field: unknown to old readers, optional here.
        let dof = (obj["dof"] as? Bool) ?? false
```

and extend the `self.init(...)` call's argument list with `, dof: dof` (after `appVersion: app`).

**(e)** In `static func from(record:appVersion:)`, extend the returned `ProvenanceStamp(...)` with `, dof: record.dof ?? false` (after `appVersion: appVersion`).

**(f)** In `ios/MyClick/Settings/ProvenanceReportView.swift`, the per-photo row (anchor — the exact current line):

```swift
                                Text("Kept \(stamp.kept) · Obscured \(stamp.obscured) · \(ObscureStyle.displayName(forToken: stamp.style))")
```

becomes:

```swift
                                Text("Kept \(stamp.kept) · Obscured \(stamp.obscured) · \(ObscureStyle.displayName(forToken: stamp.style))\(stamp.dof ? " · Depth of field" : "")")
```

- [ ] **Step 4: Run the tests to verify they pass (plus the full provenance suite)**

```
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ProvenanceStampTests \
  -only-testing:MyClickTests/ProvenanceStampAssemblyTests \
  -only-testing:MyClickTests/ProvenanceWriterReaderTests \
  -only-testing:MyClickTests/ProvenanceReportTests
```
Expected: TEST SUCCEEDED — 3 new tests pass, zero regressions (off-state tokens are byte-identical to before).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Provenance/ProvenanceStamp.swift ios/MyClick/Settings/ProvenanceReportView.swift \
  ios/MyClickTests/Provenance/ProvenanceStampTests.swift
git commit -m "feat(dof): provenance vocabulary gains the dof option (additive, no schema bump)"
```

---

### Task 7: Full test pass + device verification list

- [ ] **Step 1: Run the complete unit suite**

```
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -parallel-testing-enabled NO
```
Expected: TEST SUCCEEDED (the plan's ~24 new tests plus the whole existing suite).

- [ ] **Step 2: Push the branch**

```bash
git push -u origin HEAD
```

- [ ] **Step 3: ASK CARL before any device install** (hard rule — never push to the iPhone without explicit per-session permission). On his go, build + install with the standard recipe (memory: `project_device_build_recipe_asc_key` — source `asc.env`, `xcodebuild` with the ASC authentication key, `devicectl` install/launch; the build number auto-stamps from the git commit count).

- [ ] **Step 4: Present the numbered device test list** (positive instance segmentation is device truth — the simulator cannot exercise it):

| # | Action | Expected (PASS looks like) |
|---|--------|----------------------------|
| 1 | Take a photo of your recognised child with a stranger and background detail in frame; open the Light Table loupe; tap the new aperture button on the floating toolbar | Button turns blue; the photo re-renders: your child tack sharp, background melted into bokeh, the stranger's head still crisply mosaic'd ON TOP of the blur (never a mosaic that itself went soft) |
| 2 | Tap the aperture button again | Photo returns to the normal render; button back to grey |
| 3 | With DoF on, open Styles (palette) and tap Watercolor | Stranger's head re-renders in watercolor; the bokeh scene stays — style and option compose |
| 4 | Try the aperture button on a photo with NO people (e.g. a still life) | Banner: "Depth of field isn't available for this photo."; button stays grey; photo unchanged |
| 5 | On a DoF photo, tap a destination chip's body (lens) for a Click one subject is NOT shared into | The lens shows the DoF scene PLUS that Click's consent re-blur on the non-shared child, in the copy's style |
| 6 | Kill the app, relaunch, reopen the Light Table on the DoF photo | Photo still shows DoF; the aperture button reads ON for it (and OFF for its neighbours) |
| 7 | Flick the DoF photo to My Photos (develop), open it in Apple Photos, then open Settings > the provenance report | Photo in Apple Photos is the DoF render; its report row ends "... · Depth of field" |
| 8 | Group shot with 5+ people where your recognised child is the smallest / farthest (beyond Vision's top-4 prominence) | Child is still sharp — the crop-recovery mitigation found them; strangers all obscured |
| 9 | Double-tap into the loupe on a DoF photo and place a manual blur on a bystander's hand/head | The manual mask lands styled; the DoF scene is preserved after the edit (never a silent flat re-render) |
| 10 | Repeat 1 and 5 in landscape | Both work; nothing depends on portrait (both-orientations rule) |

- [ ] **Step 5: Record verdicts** on the wave board / To-test issue per the standing process (tag with the build number).

---

## Self-review record (authoring time)

Checked against the spec with fresh eyes before commit: §4.1 mechanics (instance isolation, lens blur outside kept instances, anonymity-grade stranger heads) → Tasks 1-2; §8 union-of-instances + 4-cap mitigation → Task 1; §8 physics honesty + quality tiers → explicitly scoped out with the v1 flat-radius named constant; §2 option-not-style → Global Constraints + enforced by there being no `ObscureStyle` case and no cascade hook; §9 DoF bullet / PROTOCOL.md §7.10 → structural layer order in Task 2; §10 ripple 1 → Task 6; pill access per §4 → Task 5; per-photo pre-develop losslessness → Task 4 (`setDepthOfField` decrypts the untouched original; develop unchanged). Type-consistency pass: `PersonInstanceMasking.keptUnionMask(in:keptFaceRects:)`, `DepthOfFieldRendering.render(original:faces:style:quality:)`, `PocketRecord.dof` / `PocketItem.dof` / `LightTableFrame.dofApplied`, `setDepthOfField(_:for:)`, `rerender(original:faces:style:for:)`, `Key.dofApplied`, `ProvenanceStamp.dof` — used identically across tasks. Placeholder scan: none (every step carries complete code or an exact command).
