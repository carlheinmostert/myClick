# Obscure Styles v2 — Phase 2 Implementation Plan (Destination Lenses)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make every publish destination on the Light Table a **lens** onto that destination's exact outgoing render, so the user sees what leaves — including the per-Click consent re-blur (Layer 2), rendered in the same coherent style as the rest of that copy — before sending.

**Architecture:** One new pure resolver, `DestinationRender`, answers "what does this photo look like as it leaves to destination X?" by mirroring the existing seal-time consent re-blur (`StreamSharedCopy`) but at **develop quality and in a chosen style**, so the on-screen lens and the sealed bytes agree. The publish model (`LightTablePublishModel`) gains a small **lens view-state** (which destination is being *viewed*, radio, independent of which are *armed*). The destination chip (`PublishBandRack`) becomes a **two-zone toggle chip** — a compact "live" zone arms, the chip body toggles the active view. The loupe re-renders to the active lens on lens change. `StreamSharedCopy.build` gains a `style` parameter so the sealed copy's consent re-blur is textured to match — closing the Phase 1 gap where it used the app default fill.

**Tech Stack:** Swift / SwiftUI, CoreImage (via the existing `ImageObscuring` obscurers), XCTest, XcodeGen. No new dependencies.

**Spec:** [docs/superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md](../specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) — Phase 2 scope is **§7 (destination lenses)** and its prerequisite **§6 per-(photo, destination) render resolution** (the resolution rules at the end of §6), plus the **§7.3 corollary** (consent re-blur renders in that copy's style).

## Scope — this plan and NOT this plan

**In scope (Phase 2):**

1. A **per-(photo, destination) render resolver** — a single pure function that produces the develop-quality image bytes a photo will leave as, to a given destination, in a given style, with that destination's consent set re-blurred on top (spec §6 resolution, §7.3).
2. A **lens view-state model** on the publish model — armed vs viewing, radio (at most one active view), viewing independent of arming (spec §7.2).
3. The **two-zone toggle chip** UI on the destination rack — a compact live/arm zone + a chip-body view toggle (spec §7.2).
4. **Table (loupe) re-render on lens change** — the centred photo flips to the active destination's exact outgoing render, and back to your copy when the lens clears (spec §7.2).
5. **Consent-styled-to-match rendering** — the consent re-blur (`StreamSharedCopy`) renders in the copy's style, so a mosaic photo gains mosaic'd re-blurred faces, never a foreign smudge (spec §7.3 corollary). This threads the same style into both the on-screen lens and the sealed bytes so they agree.

**Explicitly OUT of scope — LATER slices (named, not planned here):**

- **Depth-of-field** (spec §4.1, §8) — the fake-DoF option (person-instance segmentation + lens bokeh). A separate later plan.
- **The removal tool** (spec §4.2) — LaMa inpainting erase-a-stranger tool mode. A separate later plan (bench work is on `feature/remove_people`).
- **Per-Click house styles** (spec §5 layer 3) — a Click carrying its own default style. A separate later plan. **Consequence for THIS plan:** because per-Click styles do not exist yet, a destination lens in Phase 2 renders in the photo's **app-default / per-photo effective style** (the same style the local copy uses), not a distinct per-Click style. The lens's genuine Phase 2 value is making the **consent re-blur visible, styled to match**. When per-Click styles land, the resolver's `style:` argument is simply fed the Click's house style instead of the effective style — no resolver redesign.
- **Per-photo-per-Click tweaks** (spec §5 layer 5) — editing a single destination's copy through an active lens. A separate later plan.
- **Mode B house-style preview** (spec §5 layer 3, §6) — the batch-grid preview in the Click's style. A separate later plan.

## Repo / branch discipline

- **Code repo:** the myClick iOS worktree; app code lives under `ios/`. All paths below are repo-relative.
- **Branch:** engineering code branches off **`staging`** (never `main`; the two have diverged). Confirm the branch name with Carl at kickoff; suggested `feat/obscure-styles-v2-phase2-lenses`. This plan builds on the Phase 1 branch's landed work (`ObscureStyle`, `StyleFill.Quality`, the `ImageObscuring` style/quality protocol, `LightTableSession.effectiveStyle`/`setStyleOverride`) — confirm Phase 1 has merged to `staging` before starting.
- The `.xcodeproj` is git-ignored and XcodeGen-generated: after ADDING or MOVING any file, run `cd ios && xcodegen generate` before building or testing.
- Push to origin after every task's commit lands (off-machine backup discipline).

## Global Constraints

- **Min target:** iOS 17+, iPhone 12+ (as configured; do not change `project.yml` deployment settings).
- **No third-party dependencies.** CoreImage / Vision / SwiftUI / UIKit only.
- **Fail-closed:** a subject whose per-Click distribute flag is not an explicit `true` (sharing-off OR unknown) is re-blurred; a failed render returns nil and the caller never surfaces or persists a clear/under-blurred copy. Every new render path preserves this. A lens that cannot render falls back to showing your copy with a loud caption — never a silently under-blurred destination render.
- **No persistent biometric for unconsented faces:** the resolver consumes the same already-decided `FaceRecord` sets and the same per-Click distribute reads the seal path uses; nothing here touches embeddings or creates a biometric.
- **On-device only:** the resolver, the lens state, and the re-render all run on-device against the encrypted pocket and on-device roster reads. No new server data-flow; the relay never sees a name or a lens.
- **Consent re-blur is a hard invariant (per-Click distribution consent):** opting a child into Click X is not consent to show them in Click Y's copy. The resolver's re-blur set is derived ONLY from a fresh per-Click distribute read, fail-closed. Never de-automate it.
- **Develop is the leak boundary:** the lens is a *pre-develop* preview; nothing the lens does writes to Apple Photos. Publish/save still routes through the existing `saveToMyPhotos` / relay gates unchanged.
- **Protocol spec first:** the render resolution and the consent-styled-to-match corollary are already normative in the spec (§6, §7.3). If any of the sealed-bytes behaviour here changes the wire contract (it should not — it changes only the FILL texture of already-blurred regions), update `PROTOCOL.md` (myclick-protocol repo) BEFORE the change lands and confirm it before merging to `staging`.
- **No emojis** in code, docs, or commits. Founder-voice plain-English user-facing copy ("Viewing Class 3B", "photographer", never "capturer").
- **UI conventions:** monochrome + a single blue action accent (`Color.accentColor`); the active-view chip is unmistakably marked; no popups, no blank forms. Both chip zones must be comfortably hittable in **both orientations** (spec §7.5 — device verification owed at the end).
- **xcodegen before builds:** run `cd ios && xcodegen generate` after adding files.
- **Tests:** scheme **`MyClick`** (project `ios/MyClick.xcodeproj`, default test plan **`MyClick.xctestplan`** — it already skips the hardware-dependent Vision/CoreML tests on headless runners). Run from `ios/`:
  ```
  xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
    -only-testing:MyClickTests/<ClassName>
  ```

## File structure

| File | Responsibility |
| --- | --- |
| `ios/MyClick/Review/LightTable/Publish/DestinationRender.swift` (new) | The pure per-(photo, destination) render resolver: reviewed render + faces + per-Click distribute + style → the develop-quality outgoing image, with consent re-blur styled to match |
| `ios/MyClick/StreamingUI/Crypto/StreamSharedCopy.swift` (modify) | `build` gains a `style: ObscureStyle` parameter (default `.factoryDefault` for back-compat) so the SEALED consent re-blur matches the copy's style; delegates the mask math to `DestinationRender` |
| `ios/MyClick/StreamingUI/Api/SupabaseStreamRelayApiClient.swift` (modify) | Pass the frame's effective style into `StreamSharedCopy().build(...)` at seal time so on-screen lens and sealed bytes agree |
| `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift` (modify) | Lens view-state: `viewingDestinationID`, `setViewing`, `clearViewing`, radio; `isViewing(_:)`; a `lensCaption` |
| `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift` (modify) | Two-zone toggle chip: compact live/arm zone + chip-body view toggle; active-view mark; caption |
| `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift` (modify) | On lens change, re-render the centred loupe photo to the active destination's outgoing render; restore your copy on clear |
| `ios/MyClick/Review/LightTable/LightTableView.swift` (modify) | Wire the resolver + a per-frame distribute read into the loupe's lens re-render; pass style |
| Tests | `ios/MyClickTests/LightTable/DestinationRenderTests.swift` (new), `ios/MyClickTests/StreamingUI/StreamSharedCopyStyleTests.swift` (new), `ios/MyClickTests/LightTable/LightTablePublishModelLensTests.swift` (new) |

---

### Task 1: The per-(photo, destination) render resolver

**Files:**
- Create: `ios/MyClick/Review/LightTable/Publish/DestinationRender.swift`
- Test: `ios/MyClickTests/LightTable/DestinationRenderTests.swift`

**Interfaces:**
- Consumes: `ImageObscuring` + its `obscure(_:blurring:style:quality:)` (Phase 1), `FaceRecord` (`rect`, `isMatch`, `isHidden`, `personID`), `ObscureStyle`, `StyleFill.Quality`, `PersonID` (= `UUID`).
- Produces: `struct DestinationRender` with `init(obscurer: ImageObscuring = SegmentationObscurer())`; `struct Result { let image: CGImage; let reblurredPersonIDs: Set<PersonID> }`; `func resolve(reviewed: CGImage, faces: [FaceRecord], distributeByPerson: [PersonID: Bool], style: ObscureStyle, quality: StyleFill.Quality) -> Result?`; and the pure `static func reblurRects(faces: [FaceRecord], distributeByPerson: [PersonID: Bool]) -> (rects: [CGRect], personIDs: Set<PersonID>)`. Tasks 2 and 5 consume these.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/DestinationRenderTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class DestinationRenderTests: XCTestCase {

    /// Records the (boxes, style, quality) it was asked to obscure with, and returns the input
    /// unchanged — so tests assert on WHAT was requested without depending on CoreImage output.
    private final class RecordingObscurer: ImageObscuring {
        var seenBoxes: [[CGRect]] = []
        var seenStyles: [ObscureStyle] = []
        var seenQualities: [StyleFill.Quality] = []
        var returnNil = false
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenBoxes.append(boxes)
            seenStyles.append(style)
            seenQualities.append(quality)
            return returnNil ? nil : image
        }
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func face(_ personID: PersonID?, hidden: Bool = false, match: Bool = true,
                      x: CGFloat = 0) -> FaceRecord {
        FaceRecord(rect: CGRect(x: x, y: 0, width: 10, height: 10), isMatch: match, isHidden: hidden,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// The reblur rect derivation is the SAME fail-closed rule the seal path uses: a recognised,
    /// not-hidden subject whose distribute flag is not an explicit `true` is re-blurred.
    func test_reblurRects_failClosed_onlyExplicitTrueStaysClear() {
        let cleared = UUID(), off = UUID(), unknown = UUID()
        let faces = [
            face(cleared, x: 0),                 // explicit true -> clear
            face(off, x: 20),                    // explicit false -> reblur
            face(unknown, x: 40),                // absent from map -> reblur (fail-closed)
            face(nil, x: 60),                    // stranger/manual (no person id) -> skip (already obscured)
            face(cleared, hidden: true, x: 80),  // already hidden -> skip (already blurred)
        ]
        let distribute: [PersonID: Bool] = [cleared: true, off: false]
        let (rects, ids) = DestinationRender.reblurRects(faces: faces, distributeByPerson: distribute)
        XCTAssertEqual(ids, [off, unknown])
        XCTAssertEqual(Set(rects.map(\.origin.x)), [20, 40])
    }

    /// resolve() adds the reblur boxes in the REQUESTED style at develop quality, and reports who it blurred.
    func test_resolve_reblursInRequestedStyleAndQuality() throws {
        let off = UUID()
        let obscurer = RecordingObscurer()
        let render = DestinationRender(obscurer: obscurer)
        let result = try XCTUnwrap(render.resolve(
            reviewed: blank(120),
            faces: [face(off, x: 20)],
            distributeByPerson: [:],                      // off is unknown -> reblur
            style: .painterly(.watercolor), quality: .develop))
        XCTAssertEqual(result.reblurredPersonIDs, [off])
        XCTAssertEqual(obscurer.seenStyles, [.painterly(.watercolor)])
        XCTAssertEqual(obscurer.seenQualities, [.develop])
        XCTAssertEqual(obscurer.seenBoxes.first?.map(\.origin.x), [20])
    }

    /// Everyone sharing-on -> NO extra obscure call; the reviewed image is returned as-is.
    func test_resolve_allClear_returnsReviewedUntouched_noObscureCall() throws {
        let cleared = UUID()
        let obscurer = RecordingObscurer()
        let render = DestinationRender(obscurer: obscurer)
        let reviewed = blank(64)
        let result = try XCTUnwrap(render.resolve(
            reviewed: reviewed, faces: [face(cleared)],
            distributeByPerson: [cleared: true], style: .mosaic(.square), quality: .develop))
        XCTAssertTrue(result.reblurredPersonIDs.isEmpty)
        XCTAssertTrue(obscurer.seenBoxes.isEmpty, "no sharing-off subjects -> no re-obscure")
        XCTAssertEqual(result.image.width, reviewed.width)
    }

    /// FAIL-CLOSED: a nil obscure result yields a nil resolve (the caller must not show a clear copy).
    func test_resolve_obscureFailure_returnsNil() {
        let off = UUID()
        let obscurer = RecordingObscurer(); obscurer.returnNil = true
        let render = DestinationRender(obscurer: obscurer)
        XCTAssertNil(render.resolve(reviewed: blank(64), faces: [face(off)],
                                    distributeByPerson: [:], style: .mosaic(.square), quality: .develop))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/DestinationRenderTests 2>&1 | tail -5
```

Expected: **build FAILURE** — `cannot find 'DestinationRender' in scope`.

- [ ] **Step 3: Implement**

Create `ios/MyClick/Review/LightTable/Publish/DestinationRender.swift`:

```swift
import CoreGraphics

/// THE PER-(PHOTO, DESTINATION) RENDER RESOLVER (Obscure Styles v2, Phase 2 — destination lenses).
///
/// Answers the one question the Light Table lens needs: "what does this photo look like AS IT LEAVES to
/// destination X?" It takes the already-reviewed obscured render (strangers + hidden faces already blurred
/// at review time) and ADDS the per-Click consent re-blur (Layer 2 — spec section 7.1) ON TOP, in the SAME
/// style as the rest of the copy (spec section 7.3 corollary: a mosaic photo gains mosaic'd re-blurred
/// faces, never a foreign smudge — one copy, one coherent texture).
///
/// This is the on-device counterpart to the seal-time masking in `StreamSharedCopy` — it uses the SAME
/// fail-closed re-blur rule and the SAME obscurer, so the on-screen lens and the sealed bytes agree. The
/// difference is only that it renders at develop quality in a chosen style; `StreamSharedCopy` delegates its
/// mask math here so the two never drift.
///
/// FAIL-CLOSED (per-Click distribution consent is a hard invariant): a recognised, not-hidden subject whose
/// distribute flag is not an explicit `true` (sharing-off OR unknown / absent from the fresh read) is
/// re-blurred. Only an explicit `true` keeps a face clear. A stale/missing read can only over-blur.
struct DestinationRender {

    let obscurer: ImageObscuring

    init(obscurer: ImageObscuring = SegmentationObscurer()) {
        self.obscurer = obscurer
    }

    struct Result {
        /// The outgoing render for this destination: the reviewed render with sharing-off subjects
        /// additionally blurred, in the requested style.
        let image: CGImage
        /// The person ids this resolve re-blurred (sharing-off / unknown) — so a caller can stamp the
        /// face-region sidecar's `blurred` flags to match the pixels (the seal path uses this).
        let reblurredPersonIDs: Set<PersonID>
    }

    /// The face rects to ADD blur for (and the matching person ids), per the fail-closed rule. Pure, so it
    /// is unit-tested with no CoreImage and shared byte-for-byte with the seal path.
    static func reblurRects(faces: [FaceRecord],
                            distributeByPerson: [PersonID: Bool]) -> (rects: [CGRect], personIDs: Set<PersonID>) {
        var ids: Set<PersonID> = []
        var rects: [CGRect] = []
        for face in faces {
            // Key on the REAL server person id: distribute consent is keyed by person_id. A face with no
            // person id is a stranger / manual face — already obscured in the reviewed render, so skip it.
            guard let personID = face.personID else { continue }
            if face.isHidden { continue }               // already blurred in the reviewed render
            if !face.isMatch { continue }               // not a recognised subject
            if distributeByPerson[personID] == true { continue }   // explicit true -> stays clear
            ids.insert(personID)
            rects.append(face.rect)
        }
        return (rects, ids)
    }

    /// Produce the destination's outgoing render. Returns nil ONLY when the obscurer fails — the caller then
    /// bails fail-closed (never shows/persists a clear or under-blurred copy).
    func resolve(reviewed: CGImage, faces: [FaceRecord], distributeByPerson: [PersonID: Bool],
                 style: ObscureStyle, quality: StyleFill.Quality) -> Result? {
        let (rects, ids) = Self.reblurRects(faces: faces, distributeByPerson: distributeByPerson)
        // All subjects sharing-on -> the reviewed copy IS the destination copy (no re-obscure).
        guard !rects.isEmpty else { return Result(image: reviewed, reblurredPersonIDs: []) }
        guard let masked = obscurer.obscure(reviewed, blurring: rects, style: style, quality: quality) else {
            return nil
        }
        return Result(image: masked, reblurredPersonIDs: ids)
    }
}
```

- [ ] **Step 4: Run the test to verify it passes**

Same command as Step 2. Expected: **TEST SUCCEEDED**, 4/4.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/Publish/DestinationRender.swift \
        ios/MyClickTests/LightTable/DestinationRenderTests.swift
git commit -m "feat(lenses): per-(photo,destination) render resolver — consent re-blur styled to match, fail-closed"
```

---

### Task 2: Consent re-blur styled to match (seal path)

**Files:**
- Modify: `ios/MyClick/StreamingUI/Crypto/StreamSharedCopy.swift`
- Modify: `ios/MyClick/StreamingUI/Api/SupabaseStreamRelayApiClient.swift`
- Test: `ios/MyClickTests/StreamingUI/StreamSharedCopyStyleTests.swift`

**Interfaces:**
- Consumes: `DestinationRender.reblurRects` (Task 1), `ImageCodec.decode` / `ImageCodec.encodeJPEG` (existing, in `ios/MyClick/Store/Pocket/ImageCodec.swift`), `ObscureStyle`, `StyleFill.Quality`.
- Produces: `StreamSharedCopy.build(reviewedJPEG: Data, faces: [FaceRecord], distributeByPerson: [UUID: Bool], style: ObscureStyle = .factoryDefault) throws -> Result` (the `style` parameter is NEW, defaulted for back-compat). `Result` is unchanged (`jpeg`, `blurredPersonIDs`).

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/StreamingUI/StreamSharedCopyStyleTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class StreamSharedCopyStyleTests: XCTestCase {

    /// Records the style/quality it was asked for; returns the input so the JPEG round-trips.
    private final class RecordingObscurer: ImageObscuring {
        var seenStyles: [ObscureStyle] = []
        var seenQualities: [StyleFill.Quality] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenStyles.append(style); seenQualities.append(quality); return image
        }
    }

    private func blankJPEG(_ side: Int) throws -> Data {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try ImageCodec.encodeJPEG(ctx.makeImage()!)
    }

    private func face(_ personID: UUID?) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true, isHidden: false,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// A sharing-off subject is re-blurred in the REQUESTED STYLE at develop quality — never a foreign fill.
    func test_build_reblursInRequestedStyle() throws {
        let off = UUID()
        let obscurer = RecordingObscurer()
        let copy = StreamSharedCopy(obscurer: obscurer)
        let result = try copy.build(reviewedJPEG: blankJPEG(120), faces: [face(off)],
                                    distributeByPerson: [:], style: .mosaic(.hex))
        XCTAssertEqual(result.blurredPersonIDs, [off])
        XCTAssertEqual(obscurer.seenStyles, [.mosaic(.hex)])
        XCTAssertEqual(obscurer.seenQualities, [.develop])
    }

    /// Back-compat: the pre-Phase-2 call shape (no style) still compiles and defaults to the factory style.
    func test_build_defaultStyle_isFactoryDefault() throws {
        let off = UUID()
        let obscurer = RecordingObscurer()
        let copy = StreamSharedCopy(obscurer: obscurer)
        _ = try copy.build(reviewedJPEG: blankJPEG(64), faces: [face(off)], distributeByPerson: [:])
        XCTAssertEqual(obscurer.seenStyles, [.factoryDefault])
    }

    /// All-clear still short-circuits to the reviewed bytes untouched (no re-obscure).
    func test_build_allClear_returnsReviewedUntouched() throws {
        let cleared = UUID()
        let obscurer = RecordingObscurer()
        let reviewed = try blankJPEG(64)
        let copy = StreamSharedCopy(obscurer: obscurer)
        let result = try copy.build(reviewedJPEG: reviewed, faces: [face(cleared)],
                                    distributeByPerson: [cleared: true], style: .painterly(.dots))
        XCTAssertTrue(result.blurredPersonIDs.isEmpty)
        XCTAssertTrue(obscurer.seenStyles.isEmpty)
        XCTAssertEqual(result.jpeg, reviewed)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/StreamSharedCopyStyleTests 2>&1 | tail -5
```

Expected: **build FAILURE** — extra argument `style` in call (the current `build` has no `style` parameter).

- [ ] **Step 3: Implement**

(a) In `ios/MyClick/StreamingUI/Crypto/StreamSharedCopy.swift`, replace the `build` method (currently `func build(reviewedJPEG:faces:distributeByPerson:) throws -> Result`) with the styled form that delegates its mask math to `DestinationRender.reblurRects` so the two paths never drift:

```swift
    /// Build the per-Click shared copy from the reviewed render + its face set.
    ///
    /// - Parameters:
    ///   - reviewedJPEG: the already-obscured reviewed render bytes (from `sealableReviewedCopy`).
    ///   - faces: the capture's `FaceRecord` set (subject person id + rect + isHidden).
    ///   - distributeByPerson: a FRESH read of per-person distribution consent for the TARGET Click.
    ///     Missing keys are treated as `false` (fail-closed).
    ///   - style: the STYLE the sharing-off re-blur is rendered in (Obscure Styles v2, spec section 7.3
    ///     corollary — the re-blur matches the copy's texture, never a foreign fill). Defaults to the
    ///     factory style for back-compat with any pre-Phase-2 call site.
    /// - Returns: the shared-copy JPEG + the set of person ids it blurred.
    func build(reviewedJPEG: Data, faces: [FaceRecord], distributeByPerson: [UUID: Bool],
               style: ObscureStyle = .factoryDefault) throws -> Result {
        // The SAME fail-closed reblur rule the on-screen lens uses (shared with `DestinationRender`), so the
        // sealed bytes and the lens agree.
        let (addRects, blurredPersonIDs) = DestinationRender.reblurRects(
            faces: faces, distributeByPerson: distributeByPerson)

        // All subjects sharing-on -> the reviewed copy IS the shared copy.
        guard !addRects.isEmpty else {
            return Result(jpeg: reviewedJPEG, blurredPersonIDs: [])
        }

        // Add the sharing-off blur on top of the reviewed render, in the copy's STYLE at develop quality,
        // using the SAME obscurer the review path uses. Fail loud if decode/obscure/encode fails (no silent
        // fallback to the un-blurred copy — that would leak a sharing-off child).
        let render = try ImageCodec.decode(reviewedJPEG)
        guard let masked = obscurer.obscure(render, blurring: addRects, style: style, quality: .develop) else {
            throw StreamSharedCopyError.obscureFailed
        }
        let jpeg = try ImageCodec.encodeJPEG(masked)
        return Result(jpeg: jpeg, blurredPersonIDs: blurredPersonIDs)
    }
```

(b) In `ios/MyClick/StreamingUI/Api/SupabaseStreamRelayApiClient.swift`, the seal path (around line 291-296, inside the detached seal task) currently calls `StreamSharedCopy().build(reviewedJPEG: reviewed.jpeg, faces: reviewed.faces, distributeByPerson: distribute)`. Thread the frame's effective style into it so the sealed bytes match the lens the user reviewed. Add a `style` capture to the surrounding method and pass it:

- The private masking method (`sealAndUpload` / the method containing the detached seal task, around line 255-315) needs the style. Add a `style: ObscureStyle` parameter to that private method's signature and to its single caller (`publishStreamBlob`, around line 200-253), then pass it into the detached task's `build` call:

```swift
            // 2. The per-Click shared copy: blur any sharing-off / unknown subject (fail-closed), in the
            //    copy's STYLE (spec section 7.3 corollary — texture matches the rest of the copy).
            let shared = try StreamSharedCopy().build(reviewedJPEG: reviewed.jpeg, faces: reviewed.faces,
                                                      distributeByPerson: distribute, style: style)
```

- `publishStreamBlob(capture:into:publishBatchID:onProgress:)` derives `style` from the capture. The `StreamCapture` produced by `LightTablePublishModel.streamCapture(for:into:)` carries `frame.id`; the seal path resolves the reviewed bytes from the pocket by that id. The style for the frame is the session's effective style, already persisted as the pocket record's `styleToken` (Phase 1). Read it from the reviewed record: the pocket's `sealableReviewedCopy(for:)` returns `(jpeg, faces)`; extend the local resolution to also read the record's `styleToken` and construct the style, defaulting to the app default when absent:

```swift
            let reviewed = try pocket.sealableReviewedCopy(for: pocketID)
            let style = reviewed.styleToken.flatMap(ObscureStyle.init(token:))
                ?? AppSettings.storedObscureStyle()
```

NOTE: this requires `sealableReviewedCopy` to surface the `styleToken`. If `sealableReviewedCopy(for:)` does not already return the token, extend its tuple to `(jpeg: Data, faces: [FaceRecord], styleToken: String?)` in `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (the record already stores `styleToken` from Phase 1 — surface it). Update the single call site here accordingly. If the token is already exposed, use it directly. Keep the change additive and fail-closed (absent token -> app default, never Gaussian).

- [ ] **Step 4: Run to verify it passes**

Run the new suite plus the existing shared-copy suite to prove no regression:

```bash
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/StreamSharedCopyStyleTests \
  -only-testing:MyClickTests/StreamSharedCopyTests 2>&1 | tail -6
```

Expected: **TEST SUCCEEDED.** (If `StreamSharedCopyTests` does not exist, drop that `-only-testing` line.)

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/StreamingUI/Crypto/StreamSharedCopy.swift \
        ios/MyClick/StreamingUI/Api/SupabaseStreamRelayApiClient.swift \
        ios/MyClick/Store/Pocket/EncryptedPocketStore.swift \
        ios/MyClickTests/StreamingUI/StreamSharedCopyStyleTests.swift
git commit -m "feat(lenses): seal-time consent re-blur renders in the copy's style (closes Phase 1 gap)"
```

---

### Task 3: The lens view-state model

**Files:**
- Modify: `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift`
- Test: `ios/MyClickTests/LightTable/LightTablePublishModelLensTests.swift`

**Interfaces:**
- Consumes: existing `LightTablePublishModel` state — `armedClicks`, `armedIntent`, `myPhotosID`, `toggleArm(_:for:)`, `validBands(for:)`, `name(for:)`.
- Produces: `@Published private(set) var viewingDestinationID: UUID?` (nil = your copy is shown); `func setViewing(_ id: UUID?, for frame: LightTableFrame?)` (radio; passing the currently-viewed id or `nil` clears to your copy); `func isViewing(_ id: UUID) -> Bool`; `func toggleViewing(_ id: UUID, for frame: LightTableFrame?)`; `var lensCaption: String?` (nil when viewing your copy, else "Viewing <name>"). Tasks 4 and 5 consume these.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/LightTablePublishModelLensTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class LightTablePublishModelLensTests: XCTestCase {

    private func tinyImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    private func isolatedArmedStore() -> ArmedClicksStore {
        let suite = "test.lens.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ArmedClicksStore(defaults: defaults)
    }

    private func model(streamingClickIDs: [UUID]) -> LightTablePublishModel {
        LightTablePublishModel(
            relay: NonPublishingRelay(),
            clickName: { id in "Click-\(id.uuidString.prefix(4))" },
            streamingClickIDs: streamingClickIDs,
            saveToMyPhotos: { _ in true },
            armedStore: isolatedArmedStore())
    }

    private func frame() -> LightTableFrame {
        LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
    }

    /// At rest nothing is viewed (your copy). setViewing arms nothing — viewing is independent of arming.
    func test_viewing_independentOfArming() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        XCTAssertNil(m.viewingDestinationID)
        m.setViewing(a, for: f)
        XCTAssertTrue(m.isViewing(a))
        XCTAssertFalse(m.armedClicks.contains(a), "viewing must not arm")
    }

    /// RADIO: activating another destination switches the view; at most one active view at a time.
    func test_viewing_radio_atMostOne() {
        let a = UUID(), b = UUID()
        let m = model(streamingClickIDs: [a, b])
        let f = frame()
        m.setViewing(a, for: f)
        m.setViewing(b, for: f)
        XCTAssertTrue(m.isViewing(b))
        XCTAssertFalse(m.isViewing(a))
    }

    /// Re-activating the current view (or clearing) returns to your copy.
    func test_toggleViewing_returnsToYourCopy() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        m.toggleViewing(a, for: f)
        XCTAssertTrue(m.isViewing(a))
        m.toggleViewing(a, for: f)
        XCTAssertNil(m.viewingDestinationID)
        XCTAssertNil(m.lensCaption)
    }

    /// Arming does not change the view; the two are orthogonal.
    func test_arming_doesNotChangeView() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        m.toggleArm(a, for: f)
        XCTAssertTrue(m.armedClicks.contains(a))
        XCTAssertNil(m.viewingDestinationID, "arming must not start a view")
    }

    /// A caption names the current view; nil for your copy.
    func test_lensCaption_namesCurrentView() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        XCTAssertNil(m.lensCaption)
        m.setViewing(a, for: f)
        XCTAssertEqual(m.lensCaption, "Viewing \(m.name(for: a))")
    }

    /// Viewing an invalid destination (not a valid band) is ignored (fail-safe, no phantom lens).
    func test_setViewing_invalidDestination_ignored() {
        let a = UUID(), bogus = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        m.setViewing(bogus, for: f)
        XCTAssertNil(m.viewingDestinationID)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/LightTablePublishModelLensTests 2>&1 | tail -5
```

Expected: **build FAILURE** — no member `viewingDestinationID` / `setViewing`.

- [ ] **Step 3: Implement**

In `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift`:

(a) Add the published lens state next to the other `@Published` state (after `armedIntent`, ~line 122):

```swift
    /// The destination currently being VIEWED through its lens — the table shows THIS destination's exact
    /// outgoing render (spec section 7.2). nil = your copy (the local render). RADIO: at most one at a time.
    /// Viewing is INDEPENDENT of arming (`armedClicks`): peek without arming, arm without peeking. Not
    /// persisted (a lens is a transient inspection, unlike the sticky armed intent).
    @Published private(set) var viewingDestinationID: UUID?
```

(b) Add the lens API with the other public methods (near `toggleArm`, ~line 418):

```swift
    /// Set (radio) which destination is being viewed through its lens. Passing nil — or the id already
    /// viewed — returns to your copy. Ignores an id that is not a valid band right now (no phantom lens).
    /// Viewing NEVER arms (orthogonal to `armedIntent`). A destination's own render is the lens; My Photos
    /// is a valid view too (its outgoing copy IS your copy — the identity lens — but it stays selectable so
    /// the radio is uniform).
    func setViewing(_ id: UUID?, for frame: LightTableFrame?) {
        guard let id else { viewingDestinationID = nil; return }
        if viewingDestinationID == id { viewingDestinationID = nil; return }   // re-activate -> your copy
        let valid = Set(validBands(for: frame).map(\.id))
        guard valid.contains(id) else { return }
        viewingDestinationID = id
    }

    /// Toggle a destination's lens (the chip-body tap). Same radio semantics as `setViewing`.
    func toggleViewing(_ id: UUID, for frame: LightTableFrame?) {
        setViewing(id, for: frame)
    }

    /// True when the table is currently showing `id`'s outgoing render.
    func isViewing(_ id: UUID) -> Bool { viewingDestinationID == id }

    /// The caption naming the current view, or nil when your copy is shown.
    var lensCaption: String? {
        guard let id = viewingDestinationID else { return nil }
        return "Viewing \(name(for: id))"
    }
```

(c) Clear a stale lens when the destination set changes — in `updateStreamingDestinations(_:)` (~line 433), after `streamingClickIDs = ids`, add:

```swift
        // A lens onto a destination that has dropped off (streaming toggled off, or the Click left) returns
        // to your copy — never a lens onto a vanished destination.
        if let viewing = viewingDestinationID, viewing != myPhotosID, !ids.contains(viewing) {
            viewingDestinationID = nil
        }
```

- [ ] **Step 4: Run to verify it passes**

Same command as Step 2, plus the existing publish-model suite to prove no regression:

```bash
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/LightTablePublishModelLensTests \
  -only-testing:MyClickTests/LightTablePublishModelTests 2>&1 | tail -6
```

Expected: **TEST SUCCEEDED.**

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift \
        ios/MyClickTests/LightTable/LightTablePublishModelLensTests.swift
git commit -m "feat(lenses): lens view-state on the publish model — armed vs viewing, radio, independent"
```

---

### Task 4: The two-zone toggle chip

**Files:**
- Modify: `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift`

**Interfaces:**
- Consumes: `LightTablePublishModel` — `validBands(for:)`, `toggleArm(_:for:)`, `isArmed(_:)`, `toggleViewing(_:for:)`, `isViewing(_:)`, `lensCaption` (Task 3); `LightTablePublishBand`.
- Produces: no new public symbol — a refactor of the chip view inside `PublishBandRack` into a two-zone control. This task is UI-only; its gate is a device eyeball (spec §7.5), not a unit test.

- [ ] **Step 1: Refactor the chip into two tap zones**

In `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift`, replace the single-tap chip with a split control. The chip body toggles the VIEW; a compact trailing "live" zone toggles ARM. Concretely, the per-band view becomes:

```swift
    /// A destination chip is a SPLIT control (spec section 7.2, two-zone toggle chips):
    ///   - the CHIP BODY (name + coverage) toggles this destination as the ACTIVE VIEW (the table flips to
    ///     its exact outgoing render). Radio — activating another switches; re-tapping returns to your copy.
    ///   - a compact trailing "live" ZONE arms the destination for publish (the south-flick target).
    /// Viewing is independent of arming. The active-view chip is unmistakably marked (blue accent ring).
    @ViewBuilder
    private func chip(_ band: LightTablePublishBand) -> some View {
        let isViewing = model.isViewing(band.id)
        HStack(spacing: 6) {
            // CHIP BODY -> toggle the active view.
            Button {
                model.toggleViewing(band.id, for: currentFrame)
                Haptics.tap()
            } label: {
                Text(band.name)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .padding(.leading, 10)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)

            // LIVE ZONE -> arm/disarm. Compact, at the chip's trailing end. A filled dot = armed.
            Button {
                model.toggleArm(band.id, for: currentFrame)
                Haptics.tap()
            } label: {
                Image(systemName: band.armed ? "dot.radiowaves.left.and.right" : "circle")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(band.armed ? Color.accentColor : Color.secondary)
                    .padding(.trailing, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())     // full-height hit target for the live zone
            }
            .buttonStyle(.plain)
            .accessibilityLabel(band.armed ? "Armed for publish" : "Arm for publish")
        }
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(.thinMaterial)
        )
        .overlay(
            // ACTIVE-VIEW mark — the single blue accent ring, unmistakable (spec section 7.2).
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isViewing ? Color.accentColor : .clear, lineWidth: 2)
        )
        .accessibilityElement(children: .contain)
    }
```

(Keep the existing functional-colour coverage tint on the body per INV-2 — armed-but-empty red / candidate green — layered under the active-view ring; do not remove it. Wire `currentFrame` from the rack's existing centred-frame binding.)

- [ ] **Step 2: Show the lens caption**

In the rack header (the STREAMS label / caption area, ~line 38-56), render `model.lensCaption` when non-nil so the current view is named on the table:

```swift
            if let caption = model.lensCaption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
```

- [ ] **Step 3: Build to verify it compiles**

```bash
cd ios && xcodegen generate && xcodebuild build -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' 2>&1 | tail -5
```

Expected: **BUILD SUCCEEDED.**

- [ ] **Step 4: Commit**

```bash
git add ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift
git commit -m "feat(lenses): two-zone destination chip — body toggles view, live zone arms; active-view mark + caption"
```

---

### Task 5: Table re-render on lens change

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift`
- Modify: `ios/MyClick/Review/LightTable/LightTableView.swift`

**Interfaces:**
- Consumes: `LightTablePublishModel.viewingDestinationID` (Task 3), `DestinationRender` (Task 1), `LightTableSession.effectiveStyle(for:)` + `store.decryptOriginal` semantics (Phase 1) via a reviewed-copy read, the per-Click distribute read (`distributeByClick` closure the publish model already holds), `LightTableFrame.faces`.
- Produces: no new public symbol — the loupe display image is derived from the active lens.

- [ ] **Step 1: Add a lens-render helper to the inspect editor**

In `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift`, add a helper that, for the centred frame + active lens, produces the display image. When no lens is active it shows your copy (the existing render, unchanged). When a lens is active it resolves the destination render:

```swift
    /// The image to DISPLAY for `frame` given the active lens. No lens -> your copy (the reviewed render,
    /// unchanged). A lens -> that destination's exact outgoing render (its consent set re-blurred, in the
    /// photo's effective style), via `DestinationRender`. FAIL-CLOSED: if the destination render can't be
    /// produced, fall back to your copy AND surface a loud caption — never show an under-blurred lens.
    @MainActor
    private func lensImage(for frame: LightTableFrame,
                           reviewed: CGImage,
                           viewing destinationID: UUID?,
                           distributeByPerson: [PersonID: Bool]) -> (image: CGImage, failed: Bool) {
        guard let destinationID, destinationID != publishModel.myPhotosID else {
            return (reviewed, false)   // your copy (My Photos' outgoing copy IS your copy)
        }
        let style = session.effectiveStyle(for: frame.id)
        guard let result = DestinationRender().resolve(
            reviewed: reviewed, faces: frame.faces, distributeByPerson: distributeByPerson,
            style: style, quality: .develop) else {
            return (reviewed, true)    // fail-closed: your copy + a loud caption at the call site
        }
        return (result.image, false)
    }
```

- [ ] **Step 2: Re-render on lens change**

Bind the loupe's displayed image through `lensImage`, refreshing when `publishModel.viewingDestinationID` changes. Add an `.onChange` (mirroring the Phase 1 `.onChange(of: session.styleOverrides)` refresh at ~line 2141) so the centred photo flips when the lens changes:

```swift
        .onChange(of: publishModel.viewingDestinationID) { _ in refreshLensDisplay() }
```

and a `refreshLensDisplay()` that reads the reviewed copy for the centred frame, fetches the active destination's fresh distribute map (via the host-provided `distributeByClick` closure — passed down from `LightTableView`, Step 3), calls `lensImage`, and assigns the loupe's display image. On the `failed` path, set the caption to a loud plain-English fallback (e.g. "Couldn't preview that stream — showing your copy") and keep your copy shown.

- [ ] **Step 3: Wire the distribute read from LightTableView**

In `ios/MyClick/Review/LightTable/LightTableView.swift`, pass the same per-Click distribute closure the publish model already uses (`distributeByClick`) down to the inspect editor so the lens render reads the SAME consent source as the seal path — the lens and the sealed bytes must agree. The distribute map for the active destination is `await distributeByClick(viewingDestinationID)`; cache it per (frame, destination) so the hot re-render path doesn't block (mirror the publish model's `distributeCache` pattern). When `viewingDestinationID` is nil or My Photos, no read is needed.

- [ ] **Step 4: Build + run the lens + publish suites**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/DestinationRenderTests \
  -only-testing:MyClickTests/LightTablePublishModelLensTests 2>&1 | tail -6
```

Expected: **TEST SUCCEEDED**, and the app builds. (The re-render wiring itself is device-verified in Task 6 — the unit gates here are the resolver + lens-state, already proven.)

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableInspectEditor.swift \
        ios/MyClick/Review/LightTable/LightTableView.swift
git commit -m "feat(lenses): loupe re-renders to the active destination's outgoing copy on lens change (fail-closed)"
```

---

### Task 6: Device verification + provenance/protocol reconciliation

**Files:**
- Modify (if needed): `PROTOCOL.md` (myclick-protocol repo) — confirm the §7.3 corollary is normative; no wire change expected (the FILL texture of already-blurred regions changed, not the blur decision or the sealed shape).

**Interfaces:** none — this is the verification + spec-reconciliation gate that closes the plan.

- [ ] **Step 1: Build to device and run the numbered test list**

Ask Carl for per-session device permission first (never push to his iPhone unasked). Then build + install per the device recipe (`source asc.env` → `xcodebuild -authenticationKey…` → `devicectl install/launch`), and run this numbered list on device — scoped to what changed:

1. **Open the Light Table with at least two streaming Clicks and a photo that has a recognised, sharing-off child.** Expect: destination chips show as split controls (name body + a trailing live dot).
2. **Tap a destination chip's BODY.** Expect: the table flips to that destination's outgoing render; the chip gets the blue active-view ring; the header caption reads "Viewing <Click>". The sharing-off child is now re-blurred, **in the same style as the rest of the photo** (mosaic photo -> mosaic'd child, not a foreign smudge).
3. **Tap a SECOND destination chip's body.** Expect: the view switches (radio) — first chip's ring clears, second chip's ring lights, caption updates.
4. **Tap the active chip's body again.** Expect: the table returns to your copy; caption clears.
5. **Tap a chip's trailing LIVE zone.** Expect: it arms (dot fills / accent) WITHOUT changing the view — you can arm while viewing your copy, and view without arming.
6. **Arm one destination, view a different one, then south-flick to publish.** Expect: publish goes to the ARMED set (not the viewed one); the viewed lens is inspection-only.
7. **Rotate to landscape and repeat 2 + 5.** Expect: both chip zones remain comfortably hittable in both orientations (spec §7.5). If a zone is hard to hit, log it — the chip layout gets rethought; the lens concept stands.
8. **Publish to a Click and confirm the delivered copy matches what the lens showed** (the sealed bytes and the lens agree — same consent set, same style).

- [ ] **Step 2: Confirm protocol reconciliation**

Confirm with the protocol-spec owner that PROTOCOL.md's per-Click shared-copy section reflects "consent re-blur renders in the copy's style" (spec §7.3). This is a FILL-texture change inside already-blurred regions — it does not change the seal shape, the sidecar, or the wire contract — so no migration. If PROTOCOL.md needs a one-line note, land it BEFORE merging this branch to `staging` (protocol-spec-first).

- [ ] **Step 3: Report the test table**

Emit the numbered test list above as an action/expected/verdict table in the merge/QA note, tagged with the build number the fix shipped in.

---

## Self-Review

Run against the spec (§6 resolution, §7 destination lenses) with fresh eyes.

**1. Spec coverage.**
- §7.1 "two things legible on a chip — where you are looking vs what is armed" -> Task 4 two-zone chip + Task 3 orthogonal state. ✅
- §7.2 two-zone toggle chips; live zone arms; chip body toggles active view; radio; viewing independent of arming; active-view mark + caption -> Tasks 3 (state) + 4 (UI). ✅
- §7.2 "the table flips to that Click's exact outgoing render (its house style, its consent set)" -> Task 5 (re-render) + Task 1 (resolver). House style is a LATER slice, so Phase 2 uses the effective style — explicitly scoped in "Scope". ✅
- §7.2 "returning to your copy is another tap" -> Task 3 `toggleViewing` / `setViewing` radio-to-clear. ✅
- §7.3 trust bonus — consent layer visible before send -> Task 5 loupe re-render shows the re-blurred child. ✅
- §7.3 corollary — consent re-blur renders in that copy's style -> Task 2 (seal) + Task 1 (resolver), same rule shared. ✅
- §6 resolution "per (photo, destination)" -> Task 1 resolver formalizes the previously-scattered seam. ✅
- §7.5 risk — both zones hittable in both orientations, device verification required -> Task 6 step 1.7. ✅
- No hold/drag gestures anywhere (§7.2) -> all interactions are plain taps (Tasks 3-4). ✅

**2. Placeholder scan.** No "TBD/TODO/handle edge cases/similar to Task N". Every code step shows complete code; the two UI/wiring steps (Task 4, Task 5 steps 2-3) describe exact SwiftUI with named symbols and are gated by a build + device eyeball rather than a unit test, which is correct for view chrome. The one conditional (Task 2 step 3 `sealableReviewedCopy` may already surface the token) is spelled out with the exact additive change if not.

**3. Type consistency.**
- `DestinationRender.reblurRects(faces:distributeByPerson:) -> (rects:, personIDs:)` — defined Task 1, consumed by `StreamSharedCopy.build` Task 2. ✅
- `DestinationRender.resolve(reviewed:faces:distributeByPerson:style:quality:) -> Result?` with `Result { image, reblurredPersonIDs }` — Task 1, consumed Task 5 (`result.image`). ✅
- `StreamSharedCopy.build(reviewedJPEG:faces:distributeByPerson:style:)` with `style` defaulted `.factoryDefault` — Task 2. ✅
- `LightTablePublishModel.viewingDestinationID` / `setViewing(_:for:)` / `toggleViewing(_:for:)` / `isViewing(_:)` / `lensCaption` — Task 3, consumed Tasks 4-5. ✅
- `ImageObscuring.obscure(_:blurring:style:quality:)` — Phase 1 protocol, used consistently (`.develop`). ✅
- `PersonID` (= `UUID`) used in resolver signatures; `LightTablePublishModel` public arm/view API keys on `UUID` — both aliases resolve to `UUID`, consistent at the call sites. ✅

No gaps found.

## Execution Handoff

**Plan complete and saved to `docs/superpowers/plans/2026-07-07-obscure-styles-phase2-destination-lenses.md`. Two execution options:**

**1. Subagent-Driven (recommended)** — I dispatch a fresh subagent per task, review between tasks, fast iteration.

**2. Inline Execution** — Execute tasks in this session using executing-plans, batch execution with checkpoints.

**Which approach?**
