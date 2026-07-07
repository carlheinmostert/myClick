# Obscure Styles v2 — Phase 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the retired Gaussian obscuring fill with a family of selectable styles — mosaic (square / hex / crystal), painterly (watercolor / dots), and sticker (smiley / star / heart glyph over an anonymity blur) — selectable as an app default in Settings (live-rendered swatches) and per photo at the Light Table (a style rack grown from the floating tool pill), with the provenance stamp carrying the new style vocabulary.

**Architecture:** The obscurers' mask / feather / fail-closed decision machinery is untouched; only the FILL inside the mask becomes pluggable. A new `ObscureStyle` value type names the styles; a new `StyleFill` enum renders each style's full-frame fill layer (with per-style anonymity-gate floors that cannot be configured below); the `ImageObscuring` protocol gains a style + quality parameter with a compatibility extension so every existing call site keeps compiling and renders the stored app default. Per-photo style rides the pocket sidecar (`styleToken`) and the provenance stamp (`style` field, with `"gaussian"` as the legacy value for pre-styles photos).

**Tech Stack:** Swift / SwiftUI, CoreImage (CIPixellate, CIHexagonalPixellate, CICrystallize, CIGaussianBlur, CIColorPosterize, CIBloom, CIPointillize, CISourceOverCompositing — all stock, no third-party), XCTest, XcodeGen, asset-catalog PDF vector glyphs.

**Spec:** [docs/superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md](../specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) — Phase 1 scope is §3 (styles, minus §3.4 soft-focus which is presumed cut), §5 layers 1/2/4 (factory default, app default, per-photo override), §8 (anonymity gate), §9 items 1+3 (provenance vocabulary; head-cutout pointer already landed with the spec). **Out of scope (Phase 2+):** destination lenses (§6), depth-of-field (§4.1, §7), removal (§4.2), per-Click house styles (§5 layer 3), per-photo-per-Click tweaks (§5 layer 5), Mode B house-style preview, the consent re-blur restyle corollary (§6.3 — `StreamSharedCopy` keeps the app-default fill in Phase 1).

## Repo / branch discipline

- **Code repo:** the myClick iOS worktree; app code lives under `ios/`. All paths below are repo-relative.
- **Branch:** engineering code branches off **`staging`** (never `main`; the two have diverged). Confirm the branch name with Carl at kickoff; suggested `feat/obscure-styles-v2-phase1`.
- The `.xcodeproj` is git-ignored and XcodeGen-generated: after ADDING or MOVING any file, run `cd ios && xcodegen generate` before building or testing.
- Push to origin after every task's commit lands (off-machine backup discipline).

## Global Constraints

- **Min target:** iOS 17+, iPhone 12+ (as configured; do not change `project.yml` deployment settings).
- **No third-party dependencies.** CoreImage / Vision / SwiftUI / UIKit only.
- **Fail-closed:** an undecidable face is obscured; a failed fill render returns nil and the caller never surfaces or persists the clear original. Every new render path preserves this.
- **No persistent biometric for unconsented faces:** styles consume the same already-decided box sets; nothing here touches embeddings (spec §8, restated).
- **Anonymity gate floors (spec §8):** mosaic = fixed block COUNT per face (~9 blocks across the largest face's width; block size can never shrink below `faceWidth / 9` nor below an absolute 8 px floor); painterly = minimum smoothing/dot radius relative to face size; sticker = the underlying blur is the guarantee, the glyph is free decoration.
- **Protocol spec first:** the PROTOCOL.md §8-floors normative text (myclick-protocol repo) is being written by a SEPARATE agent and must land before this branch merges to staging. Do not merge without confirming it landed.
- **Gaussian is retired:** no `.gaussian` case exists on `ObscureStyle`; `"gaussian"` survives only as the legacy provenance token so old photos still resolve to a name. Factory default is mosaic square.
- **No emojis** in code, docs, or commits. Founder-voice plain-English user-facing copy.
- **Tests:** scheme **`MyClick`** (project `ios/MyClick.xcodeproj`, default test plan `MyClick.xctestplan` — it already skips the 11 hardware-dependent Vision/CoreML tests on headless runners). Run: `xcodebuild test -project MyClick.xcodeproj -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/<ClassName>` from `ios/`.
- **UI conventions:** monochrome + single blue action accent (`Color.accentColor`), no blank forms, inline selection, no popups for entity creation.

## Live-path decision (stated per the spec's open point)

The live viewfinder path (`EllipseObscurer` via `FrameProcessor`) today runs a **full-frame `CIGaussianBlur` at radius up to 0.6 × face width on every preview frame** — that is the proven per-frame budget. `CIPixellate` and `CIHexagonalPixellate` are single-pass constant-cost samplers, strictly cheaper than a large-radius Gaussian, so **mosaic square and hex render live natively — no flag**. `CICrystallize` and `CIPointillize` are Voronoi-class filters, and the watercolor chain is three passes; none is proven at preview cadence, so the live preview uses deterministic same-cost stand-ins: **crystal → square mosaic live; painterly and sticker → a watercolor-strength Gaussian live** (the same cost class as today's live blur; the sticker glyph is not composited live). The capture/save path always renders the TRUE style. This is expressed as a `StyleFill.Quality` (`.live` / `.develop`) parameter, not a settings flag.

## File structure

| File | Responsibility |
| --- | --- |
| `ios/MyClick/Recognition/ObscureStyle.swift` (new) | The style value type: cases, variants, glyphs, token codec, Codable, display names, legacy token |
| `ios/MyClick/Recognition/StyleFill.swift` (new) | The fill strategy: per-style fill layers, gate floors, sticker glyph decoration, `Quality` |
| `ios/MyClick/Recognition/StickerGlyphLoader.swift` (new) | Rasterise the bundled vector glyph assets to CGImage |
| `ios/MyClick/Recognition/ObscurerSupport.swift` (modify) | `ImageObscuring` gains style + quality; compatibility extension reads the stored app default |
| `ios/MyClick/Recognition/EllipseObscurer.swift` (modify) | Fill block swapped for `StyleFill`; sticker decoration |
| `ios/MyClick/Recognition/SegmentationObscurer.swift` (modify) | Same swap; style threads through the fallback chain |
| `ios/MyClick/Recognition/FrameProcessor.swift` (modify) | Carries `liveStyle`, renders at `.live` quality |
| `ios/MyClick/Review/AppSettings.swift` (modify) | App-default style persistence + construction-free reader |
| `ios/MyClick/Store/Pocket/PocketJournal.swift` (modify) | `PocketRecord.styleToken` |
| `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (modify) | `putUndecided` / `update` / `PocketItem` carry the token |
| `ios/MyClick/Provenance/ProvenanceStamp.swift` (modify) | `style` field; legacy `"gaussian"` default on decode |
| `ios/MyClick/Settings/ProvenanceReportView.swift` (modify) | Report row shows the style name |
| `ios/MyClick/Viewfinder/ViewfinderModel.swift` (modify) | Capture path threads the style + token |
| `ios/MyClick/ModeB/ModeBImporter.swift` (modify) | Import path threads the style + token |
| `ios/MyClick/Review/LightTable/LightTableSession.swift` (modify) | Per-photo style map, `effectiveStyle`, `setStyleOverride`, style-aware re-obscures |
| `ios/MyClick/Review/LightTable/LightTableFrame.swift` (modify) | Frame carries `styleToken` |
| `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift` (modify) | Style-aware loupe re-render |
| `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift` (modify) | `ToggleSpec.styles` + `accentWhenOn` |
| `ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift` (modify) | `BarToggle` accent-when-on branch |
| `ios/MyClick/Review/LightTable/Pill/StyleRackView.swift` (new) | The style rack chips + variant/glyph sub-strips |
| `ios/MyClick/Review/LightTable/LightTableView.swift` (modify) | Rack state, pill toggle, rack mount |
| `ios/MyClick/Settings/ObscureStyleSection.swift` (new) | Settings picker: synthetic face + live-rendered swatches |
| `ios/MyClick/Settings/SettingsView.swift` (modify) | Mounts the section |
| `ios/scripts/make-sticker-glyphs.py` (new) | Generates the three vector PDF glyph assets |
| `ios/MyClick/Assets.xcassets/Sticker{Smiley,Star,Heart}.imageset/` (new) | The bundled glyph assets |
| Tests | `ios/MyClickTests/ObscureStyleTests.swift`, `StyleFillTests.swift`, `StickerDecorationTests.swift`, `ObscurerStyleRenderTests.swift`, `AppSettingsObscureStyleTests.swift`, `FrameProcessorStyleTests.swift`, `LightTable/LightTableSessionStyleTests.swift` (all new); `Provenance/ProvenanceStampTests.swift` (extend) |

---

### Task 1: The `ObscureStyle` model

**Files:**
- Create: `ios/MyClick/Recognition/ObscureStyle.swift`
- Test: `ios/MyClickTests/ObscureStyleTests.swift`

**Interfaces:**
- Produces: `enum ObscureStyle: Equatable, Hashable, Codable` with cases `.mosaic(MosaicVariant)`, `.painterly(PainterlyVariant)`, `.sticker(StickerGlyph)`; nested `enum MosaicVariant: String, CaseIterable { case square, hex, crystal }`, `enum PainterlyVariant: String, CaseIterable { case watercolor, dots }`, `enum StickerGlyph: String, CaseIterable { case smiley, star, heart }`; `static let factoryDefault: ObscureStyle`; `var token: String`; `init?(token: String)`; `static let legacyToken = "gaussian"`; `var displayName: String`; `static func displayName(forToken: String) -> String`; `static var allSelectable: [ObscureStyle]`. Every later task consumes these exact names.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/ObscureStyleTests.swift`:

```swift
import XCTest
@testable import MyClick

final class ObscureStyleTests: XCTestCase {
    /// The factory default is mosaic square (spec section 5 layer 1) — Gaussian is retired.
    func test_factoryDefault_isMosaicSquare() {
        XCTAssertEqual(ObscureStyle.factoryDefault, .mosaic(.square))
    }

    /// Every selectable style round-trips through its vocabulary token.
    func test_token_roundTrips_everySelectableStyle() {
        for style in ObscureStyle.allSelectable {
            XCTAssertEqual(ObscureStyle(token: style.token), style, "token \(style.token) must round-trip")
        }
        // Glyph variants round-trip too (allSelectable shows one sticker; the glyphs are style-scoped).
        for glyph in ObscureStyle.StickerGlyph.allCases {
            let s = ObscureStyle.sticker(glyph)
            XCTAssertEqual(ObscureStyle(token: s.token), s)
        }
    }

    /// The exact wire vocabulary (persisted in UserDefaults, the pocket sidecar, and provenance).
    func test_token_vocabulary_exactStrings() {
        XCTAssertEqual(ObscureStyle.mosaic(.square).token, "mosaic.square")
        XCTAssertEqual(ObscureStyle.mosaic(.hex).token, "mosaic.hex")
        XCTAssertEqual(ObscureStyle.mosaic(.crystal).token, "mosaic.crystal")
        XCTAssertEqual(ObscureStyle.painterly(.watercolor).token, "painterly.watercolor")
        XCTAssertEqual(ObscureStyle.painterly(.dots).token, "painterly.dots")
        XCTAssertEqual(ObscureStyle.sticker(.smiley).token, "sticker.smiley")
    }

    /// Gaussian is RETIRED: it is not constructible from its legacy token, and no selectable style is it.
    func test_legacyGaussianToken_isNotConstructible() {
        XCTAssertNil(ObscureStyle(token: ObscureStyle.legacyToken))
        XCTAssertNil(ObscureStyle(token: "gaussian"))
        XCTAssertNil(ObscureStyle(token: "nonsense"))
        XCTAssertNil(ObscureStyle(token: "mosaic.round"))
    }

    /// Legacy + unknown tokens still resolve to a display name (graceful, never "tampered").
    func test_displayNameForToken_resolvesLegacyAndUnknown() {
        XCTAssertEqual(ObscureStyle.displayName(forToken: "gaussian"), "Blur (legacy)")
        XCTAssertEqual(ObscureStyle.displayName(forToken: "mosaic.square"), "Mosaic")
        XCTAssertEqual(ObscureStyle.displayName(forToken: "future.style"), "future.style")
    }

    /// Codable rides the token string (a single value), so persisted shapes stay tiny and stable.
    func test_codable_roundTrip_viaTokenString() throws {
        let style = ObscureStyle.sticker(.heart)
        let data = try JSONEncoder().encode(style)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "\"sticker.heart\"")
        XCTAssertEqual(try JSONDecoder().decode(ObscureStyle.self, from: data), style)
    }

    /// The flat picker order: three mosaics, two painterlies, one sticker entry (glyphs are a sub-strip).
    func test_allSelectable_flatPickerOrder() {
        XCTAssertEqual(ObscureStyle.allSelectable, [
            .mosaic(.square), .mosaic(.hex), .mosaic(.crystal),
            .painterly(.watercolor), .painterly(.dots),
            .sticker(.smiley),
        ])
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ObscureStyleTests 2>&1 | tail -5
```

Expected: **build FAILURE** — `cannot find 'ObscureStyle' in scope`.

- [ ] **Step 3: Write the implementation**

Create `ios/MyClick/Recognition/ObscureStyle.swift`:

```swift
import Foundation

/// The user-selectable obscuring STYLE — "what do strangers look like?" (Obscure Styles v2 spec,
/// 2026-07-07). A style touches ONLY stranger heads: the mask / feather / fail-closed decision
/// machinery in the obscurers is unchanged; the style is the FILL rendered inside that mask (see
/// `StyleFill`). Gaussian is RETIRED from selection — there is deliberately NO `.gaussian` case; it
/// survives only as `legacyToken` so provenance stamps of photos developed before this change still
/// resolve to a name.
enum ObscureStyle: Equatable, Hashable {
    case mosaic(MosaicVariant)
    case painterly(PainterlyVariant)
    case sticker(StickerGlyph)

    /// The three approved mosaic variants (spec section 3.1), all native CoreImage.
    enum MosaicVariant: String, CaseIterable {
        case square      // CIPixellate — the factory default
        case hex         // CIHexagonalPixellate
        case crystal     // CICrystallize (stained-glass)
    }

    /// The two approved painterly variants (spec section 3.2). NO feature warping — hard rule: both
    /// are applied over a diffuse base only; the base blur destroys identity before any treatment.
    enum PainterlyVariant: String, CaseIterable {
        case watercolor  // gaussian base -> posterize -> bloom
        case dots        // CIPointillize
    }

    /// The initial friendly glyph set (spec section 3.3). Artwork is provisional pending the brand
    /// sprint; per-Click mascot glyphs are Phase 2 (they cascade with per-Click styles).
    enum StickerGlyph: String, CaseIterable {
        case smiley, star, heart
    }

    /// The factory default: pixel mosaic, square variant (spec section 5 layer 1) — self-explanatory,
    /// culturally read as "anonymised", and the cheapest live render.
    static let factoryDefault: ObscureStyle = .mosaic(.square)

    /// The vocabulary token persisted in UserDefaults (the app default), the pocket sidecar
    /// (`PocketRecord.styleToken`), and the provenance stamp's `style` field. "family.variant".
    var token: String {
        switch self {
        case .mosaic(let v):    return "mosaic.\(v.rawValue)"
        case .painterly(let v): return "painterly.\(v.rawValue)"
        case .sticker(let g):   return "sticker.\(g.rawValue)"
        }
    }

    /// The legacy vocabulary value for photos developed BEFORE styles existed (the retired Gaussian).
    /// Deliberately not constructible as an `ObscureStyle` — no user can select it going forward; it
    /// exists only so old stamps/records resolve to a name (spec section 1).
    static let legacyToken = "gaussian"

    /// Parse a vocabulary token. Nil for the legacy Gaussian token, unknown families, and unknown
    /// variants — callers fall back to `factoryDefault` (settings) or keep the raw token for display
    /// (provenance, via `displayName(forToken:)`).
    init?(token: String) {
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "mosaic":
            guard let v = MosaicVariant(rawValue: parts[1]) else { return nil }
            self = .mosaic(v)
        case "painterly":
            guard let v = PainterlyVariant(rawValue: parts[1]) else { return nil }
            self = .painterly(v)
        case "sticker":
            guard let g = StickerGlyph(rawValue: parts[1]) else { return nil }
            self = .sticker(g)
        default:
            return nil
        }
    }

    /// Picker display names. PROVISIONAL copy — founder-voice naming is an open spec question
    /// (section 11); one place to change when the words land.
    var displayName: String {
        switch self {
        case .mosaic(.square):        return "Mosaic"
        case .mosaic(.hex):           return "Mosaic (hex)"
        case .mosaic(.crystal):       return "Mosaic (crystal)"
        case .painterly(.watercolor): return "Watercolor"
        case .painterly(.dots):       return "Paint dots"
        case .sticker:                return "Sticker"
        }
    }

    /// Resolve ANY vocabulary token to a display name — including tokens this build cannot construct:
    /// the legacy Gaussian and unknown future tokens surface gracefully (never "tampered").
    static func displayName(forToken token: String) -> String {
        if token == legacyToken { return "Blur (legacy)" }
        return ObscureStyle(token: token)?.displayName ?? token
    }

    /// Every selectable look, in flat picker order (spec section 11: flat "one look per swatch" is the
    /// Phase 1 pick). Sticker appears ONCE — its glyph is a style-scoped sub-choice, not a new look.
    static var allSelectable: [ObscureStyle] {
        MosaicVariant.allCases.map { .mosaic($0) }
            + PainterlyVariant.allCases.map { .painterly($0) }
            + [.sticker(.smiley)]
    }
}

extension ObscureStyle: Codable {
    /// Codable as the bare token string, so the persisted shape is one small value and the vocabulary
    /// has exactly one codec (`token` / `init(token:)`).
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let style = ObscureStyle(token: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "unknown obscure-style token '\(raw)'"))
        }
        self = style
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token)
    }
}
```

- [ ] **Step 4: Run the test to verify it passes**

Same command as Step 2. Expected: **TEST SUCCEEDED**, 7/7 pass.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Recognition/ObscureStyle.swift ios/MyClickTests/ObscureStyleTests.swift
git commit -m "feat(styles): ObscureStyle model — mosaic/painterly/sticker vocabulary, gaussian retired to legacy token"
```

---

### Task 2: App-default persistence in `AppSettings`

**Files:**
- Modify: `ios/MyClick/Review/AppSettings.swift`
- Test: `ios/MyClickTests/AppSettingsObscureStyleTests.swift`

**Interfaces:**
- Consumes: `ObscureStyle` (Task 1).
- Produces: `AppSettings.obscureStyle: ObscureStyle` (`@Published`, UserDefaults-backed under key `"obscureStyle"`); `static func storedObscureStyle(defaults: UserDefaults = .standard) -> ObscureStyle` (construction-free reader — the obscurer compatibility extension, the viewfinder, Mode B, and the Light Table session all read this).

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/AppSettingsObscureStyleTests.swift`:

```swift
import XCTest
@testable import MyClick

final class AppSettingsObscureStyleTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "AppSettingsObscureStyleTests")
        defaults.removePersistentDomain(forName: "AppSettingsObscureStyleTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "AppSettingsObscureStyleTests")
        super.tearDown()
    }

    /// An absent key seeds the FACTORY default (mosaic square) — never a nil, never legacy Gaussian.
    func test_absentKey_seedsFactoryDefault() {
        XCTAssertEqual(AppSettings(defaults: defaults).obscureStyle, .mosaic(.square))
        XCTAssertEqual(AppSettings.storedObscureStyle(defaults: defaults), .mosaic(.square))
    }

    /// Setting the style persists its token; a fresh instance and the static reader both see it.
    func test_set_persists_andReadsBack() {
        let settings = AppSettings(defaults: defaults)
        settings.obscureStyle = .painterly(.watercolor)
        XCTAssertEqual(defaults.string(forKey: "obscureStyle"), "painterly.watercolor")
        XCTAssertEqual(AppSettings(defaults: defaults).obscureStyle, .painterly(.watercolor))
        XCTAssertEqual(AppSettings.storedObscureStyle(defaults: defaults), .painterly(.watercolor))
    }

    /// A stored legacy/garbage token falls back to the factory default (Gaussian is unselectable —
    /// a device that somehow persisted it can never resurrect it).
    func test_unknownOrLegacyStoredToken_fallsBackToFactoryDefault() {
        defaults.set("gaussian", forKey: "obscureStyle")
        XCTAssertEqual(AppSettings(defaults: defaults).obscureStyle, .mosaic(.square))
        defaults.set("not.a.style", forKey: "obscureStyle")
        XCTAssertEqual(AppSettings.storedObscureStyle(defaults: defaults), .mosaic(.square))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/AppSettingsObscureStyleTests 2>&1 | tail -5
```

Expected: **build FAILURE** — `value of type 'AppSettings' has no member 'obscureStyle'`.

- [ ] **Step 3: Implement**

In `ios/MyClick/Review/AppSettings.swift`:

(a) Add the key alongside the other private static keys (after `private static let micKey = "micEnabled"`):

```swift
    private static let obscureStyleKey = "obscureStyle"
```

(b) Add the property after the `micEnabled` property (before `init`):

```swift
    /// The APP-DEFAULT obscure style (Obscure Styles v2, spec section 5 layer 2) — what strangers look
    /// like in every render unless a photo carries its own Light Table override. Persisted as the
    /// vocabulary token string. A production setting (ships in every build); the Settings picker shows
    /// live-rendered swatches, never a dropdown of words. Factory default: mosaic square — Gaussian is
    /// retired and cannot be selected or stored.
    @Published var obscureStyle: ObscureStyle {
        didSet { defaults.set(obscureStyle.token, forKey: Self.obscureStyleKey) }
    }
```

(c) Seed it inside `init(defaults:)`, next to the other explicit seeds (place directly after the `micEnabled` seed line `self.micEnabled = (defaults.object(forKey: Self.micKey) as? Bool) ?? false`):

```swift
        // Absent / unknown / legacy ("gaussian") token -> the factory default. Gaussian is retired:
        // a stored legacy token can never resurrect as a live style.
        if let raw = defaults.string(forKey: Self.obscureStyleKey),
           let style = ObscureStyle(token: raw) {
            self.obscureStyle = style
        } else {
            self.obscureStyle = .factoryDefault
        }
```

NOTE: `@Published` properties must be assigned before `self` is otherwise used; this init assigns every stored property before its trailing `#if MYCLICK_DEVELOPER` block, so placing the seed with the other seeds is safe. If the compiler complains about assignment order, move the seed up beside the `captureThreshold` seed — any position among the other seeds is fine.

(d) Add the construction-free reader with the other statics (after `storedShowPeakMemory`):

```swift
    /// Construction-free reader for the app-default obscure style, for call sites without an
    /// `AppSettings` instance in hand — the `ImageObscuring` compatibility extension, the capture
    /// path, Mode B, and the Light Table session. Absent / unknown / legacy token -> factory default.
    static func storedObscureStyle(defaults: UserDefaults = .standard) -> ObscureStyle {
        guard let raw = defaults.string(forKey: obscureStyleKey),
              let style = ObscureStyle(token: raw) else { return .factoryDefault }
        return style
    }
```

- [ ] **Step 4: Run the test to verify it passes**

Same command as Step 2. Expected: **TEST SUCCEEDED**, 3/3.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/AppSettings.swift ios/MyClickTests/AppSettingsObscureStyleTests.swift
git commit -m "feat(styles): app-default obscure style persisted in AppSettings (factory default mosaic square)"
```

---

### Task 3: `StyleFill` — mosaic fills + the anonymity-gate floor

**Files:**
- Create: `ios/MyClick/Recognition/StyleFill.swift`
- Test: `ios/MyClickTests/StyleFillTests.swift`

**Interfaces:**
- Consumes: `ObscureStyle` (Task 1), `RecognitionConfig`, `sharedObscurerContext` (existing).
- Produces: `enum StyleFill` with `enum Quality { case live, develop }`; `static func fillLayer(style: ObscureStyle, quality: Quality, base: CIImage, extent: CGRect, boxes: [CGRect], config: RecognitionConfig) -> CIImage?`; gate constants + pure floors `static func mosaicBlockSize(maxFaceWidth: Double) -> Double`, `static func watercolorRadius(maxFaceWidth: Double) -> Double`, `static func dotsRadius(maxFaceWidth: Double) -> Double`. Tasks 4–7 build on this file; Task 7 calls `fillLayer` from both obscurers.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/StyleFillTests.swift`:

```swift
import XCTest
import CoreImage
import CoreGraphics
@testable import MyClick

final class StyleFillTests: XCTestCase {
    /// A deterministic multi-tone fixture (vertical thirds red/green/blue) so any fill visibly mixes
    /// colours and two identical renders can be compared byte-for-byte.
    private func thirds(_ side: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side / 3, height: side))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: side / 3, y: 0, width: side / 3, height: side))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 2 * side / 3, y: 0, width: side - 2 * side / 3, height: side))
        return ctx.makeImage()!
    }

    private func rendered(_ style: ObscureStyle, quality: StyleFill.Quality = .develop,
                          side: Int = 120, boxes: [CGRect]) -> CGImage? {
        let img = thirds(side)
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        guard let layer = StyleFill.fillLayer(style: style, quality: quality,
                                              base: CIImage(cgImage: img), extent: extent,
                                              boxes: boxes, config: .default) else { return nil }
        return sharedObscurerContext.createCGImage(layer, from: extent)
    }

    private func bytes(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }

    // MARK: the anonymity-gate floor (spec section 8 — fixed block COUNT per face)

    /// A huge face can NEVER get fine pixelation: the block size scales with the face so the face is
    /// always reduced to ~9 blocks across, whatever its pixel size (ML-reversible fine grids impossible).
    func test_mosaicBlockSize_scalesWithFace_neverFiner_thanNineAcross() {
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 1800), 200, accuracy: 0.001)
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 450), 50, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 3600), 3600.0 / 9.0)
    }

    /// The absolute floor: degenerate tiny boxes can never yield sub-8px blocks.
    func test_mosaicBlockSize_absoluteFloor() {
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 10), 8, accuracy: 0.001)
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 0), 8, accuracy: 0.001)
    }

    // MARK: rendering

    /// Every mosaic variant produces a layer that differs from the input and is deterministic.
    func test_mosaicVariants_changePixels_andAreDeterministic() {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        for variant in ObscureStyle.MosaicVariant.allCases {
            let a = rendered(.mosaic(variant), boxes: [box])
            let b = rendered(.mosaic(variant), boxes: [box])
            let original = thirds(120)
            let ab = try! XCTUnwrap(a), bb = try! XCTUnwrap(b)
            XCTAssertNotEqual(bytes(ab), bytes(original), "\(variant) fill must change the image")
            XCTAssertEqual(bytes(ab), bytes(bb), "\(variant) fill must be deterministic")
        }
    }

    /// No transparency holes: the fill layer is fully opaque everywhere (a hole would show the clear
    /// original through the mask blend).
    func test_mosaicFill_hasNoTransparency() throws {
        let img = try XCTUnwrap(rendered(.mosaic(.square), boxes: [CGRect(x: 30, y: 30, width: 60, height: 60)]))
        let px = bytes(img)
        for i in stride(from: 3, to: px.count, by: 4) {
            if px[i] != 255 { XCTFail("transparent pixel in fill layer at byte \(i)"); return }
        }
    }

    /// Live quality: crystal degrades to a square mosaic (Voronoi cost unproven at preview cadence) —
    /// its live render equals the square variant's live render, not its own develop render.
    func test_crystal_liveQuality_rendersAsSquareMosaic() throws {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        let crystalLive = try XCTUnwrap(rendered(.mosaic(.crystal), quality: .live, boxes: [box]))
        let squareLive = try XCTUnwrap(rendered(.mosaic(.square), quality: .live, boxes: [box]))
        XCTAssertEqual(bytes(crystalLive), bytes(squareLive))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/StyleFillTests 2>&1 | tail -5
```

Expected: **build FAILURE** — `cannot find 'StyleFill' in scope`.

- [ ] **Step 3: Implement**

Create `ios/MyClick/Recognition/StyleFill.swift`:

```swift
import CoreImage
import CoreGraphics

/// THE FILL STRATEGY (Obscure Styles v2, Phase 1). The obscurers' mask / feather / fail-closed
/// decision machinery is UNCHANGED — the shape stays; this renders the pluggable FILL that gets
/// masked into the stranger regions. One full-frame layer per render (exactly like the old full-frame
/// CIGaussianBlur it replaces), parameterised by the LARGEST face box — smaller faces in the same
/// frame get proportionally COARSER treatment, which only ever increases anonymity (fail-closed
/// direction).
///
/// ANONYMITY GATE (spec section 8; normative floors land in PROTOCOL.md): the per-style floors below
/// are `max()`ed into every parameter derivation — the renderer cannot be configured below them.
enum StyleFill {
    /// Render budget. `.develop` renders the TRUE style (capture/save, Light Table, Mode B, swatches).
    /// `.live` is the per-frame viewfinder budget: square/hex mosaic render natively (single-pass
    /// samplers, cheaper than the full-frame Gaussian the live path already ran); crystal degrades to
    /// square mosaic; painterly and sticker degrade to a watercolor-strength Gaussian (the same cost
    /// class as the old live blur). Deterministic mapping — no settings flag.
    enum Quality { case live, develop }

    // MARK: gate floors (spec section 8)

    /// Mosaic: a fixed block COUNT per face — ~9 blocks across the largest face's width. Count, not
    /// size: a large face at a fixed block size yields fine, ML-reversible pixelation, which must be
    /// impossible.
    static let mosaicBlocksAcrossFace: Double = 9
    /// Absolute lower bound on the mosaic block size (px), so degenerate tiny boxes can never yield
    /// near-invisible pixelation.
    static let minMosaicBlockSize: Double = 8

    /// Watercolor: base-blur radius = faceWidth / 20 (the workshop's ~10 on a ~210 px crop), floored.
    /// The base blur destroys identity BEFORE the painterly treatment — the no-warping hard rule's
    /// enforcement point.
    static let watercolorRadiusDivisor: Double = 20
    static let minWatercolorRadius: Double = 8
    static let posterizeLevels: Double = 8
    static let bloomIntensity: Double = 0.5
    static let bloomRadius: Double = 8

    /// Paint dots: CIPointillize radius = faceWidth / 16, floored.
    static let dotsRadiusDivisor: Double = 16
    static let minDotsRadius: Double = 6

    /// The mosaic block size for the largest face in frame. `max()` of the count-derived size and the
    /// absolute floor — the gate the renderer cannot go below.
    static func mosaicBlockSize(maxFaceWidth: Double) -> Double {
        max(maxFaceWidth / mosaicBlocksAcrossFace, minMosaicBlockSize)
    }

    static func watercolorRadius(maxFaceWidth: Double) -> Double {
        max(maxFaceWidth / watercolorRadiusDivisor, minWatercolorRadius)
    }

    static func dotsRadius(maxFaceWidth: Double) -> Double {
        max(maxFaceWidth / dotsRadiusDivisor, minDotsRadius)
    }

    // MARK: the fill layer

    /// The full-frame obscured LAYER the obscurer masks into the stranger regions via CIBlendWithMask.
    /// Returns nil only when a required CoreImage filter is unavailable — the caller then bails
    /// fail-closed (nil obscure result; the clear original is never surfaced).
    static func fillLayer(style: ObscureStyle, quality: Quality, base: CIImage, extent: CGRect,
                          boxes: [CGRect], config: RecognitionConfig) -> CIImage? {
        let maxFaceWidth = boxes.map { Double($0.width) }.max() ?? config.minBlurRadius
        let clamped = base.clampedToExtent()
        switch (style, quality) {
        case (.mosaic(.square), _):
            return centeredFilter(name: "CIPixellate", input: clamped, extent: extent,
                                  parameters: [kCIInputScaleKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.mosaic(.hex), _):
            return centeredFilter(name: "CIHexagonalPixellate", input: clamped, extent: extent,
                                  parameters: [kCIInputScaleKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.mosaic(.crystal), .develop):
            // Cell radius = the block size, so a crystal cell is never finer than a square block.
            return centeredFilter(name: "CICrystallize", input: clamped, extent: extent,
                                  parameters: [kCIInputRadiusKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.mosaic(.crystal), .live):
            // Live stand-in: square mosaic (Voronoi crystallize unproven at preview cadence).
            return centeredFilter(name: "CIPixellate", input: clamped, extent: extent,
                                  parameters: [kCIInputScaleKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.painterly(.watercolor), .develop):
            // Diffuse base FIRST (identity destroyed), then posterize + bloom (spec section 3.2).
            let blurred = clamped.applyingFilter("CIGaussianBlur",
                parameters: [kCIInputRadiusKey: watercolorRadius(maxFaceWidth: maxFaceWidth)])
            guard let posterized = CIFilter(name: "CIColorPosterize", parameters: [
                kCIInputImageKey: blurred,
                "inputLevels": posterizeLevels,
            ])?.outputImage else { return nil }
            guard let bloomed = CIFilter(name: "CIBloom", parameters: [
                kCIInputImageKey: posterized.clampedToExtent(),
                kCIInputIntensityKey: bloomIntensity,
                kCIInputRadiusKey: bloomRadius,
            ])?.outputImage else { return nil }
            return bloomed.cropped(to: extent)
        case (.painterly(.dots), .develop):
            return centeredFilter(name: "CIPointillize", input: clamped, extent: extent,
                                  parameters: [kCIInputRadiusKey: dotsRadius(maxFaceWidth: maxFaceWidth)])
        case (.sticker, _), (.painterly, .live):
            // Sticker's GUARANTEE layer (the glyph above it is free decoration, spec section 3.3), and
            // the live stand-in for both painterly variants: a watercolor-strength Gaussian.
            return clamped
                .applyingFilter("CIGaussianBlur",
                    parameters: [kCIInputRadiusKey: watercolorRadius(maxFaceWidth: maxFaceWidth)])
                .cropped(to: extent)
        }
    }

    /// Apply one geometry filter with `inputCenter` pinned to the extent's origin-side centre so the
    /// block grid is deterministic (CIPixellate-family filters default their centre to (150,150),
    /// which would shift the grid with no functional benefit). Nil when the filter is unavailable.
    private static func centeredFilter(name: String, input: CIImage, extent: CGRect,
                                       parameters: [String: Any]) -> CIImage? {
        var params = parameters
        params[kCIInputImageKey] = input
        params[kCIInputCenterKey] = CIVector(x: extent.midX, y: extent.midY)
        guard let out = CIFilter(name: name, parameters: params)?.outputImage else { return nil }
        return out.cropped(to: extent)
    }
}
```

- [ ] **Step 4: Run the test to verify it passes**

Same command as Step 2. Expected: **TEST SUCCEEDED**, 6/6. (Painterly `.develop` cases are exercised in Task 4's tests; this task's test compiles them.)

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Recognition/StyleFill.swift ios/MyClickTests/StyleFillTests.swift
git commit -m "feat(styles): StyleFill mosaic fills with fixed-block-count anonymity gate + live/develop quality"
```

---

### Task 4: `StyleFill` — painterly renders

**Files:**
- Modify: `ios/MyClickTests/StyleFillTests.swift` (add tests; `StyleFill.swift` already implements the painterly branches in Task 3 — this task PROVES them)

**Interfaces:**
- Consumes / Produces: unchanged from Task 3.

- [ ] **Step 1: Add the painterly tests**

Append inside `final class StyleFillTests` in `ios/MyClickTests/StyleFillTests.swift`:

```swift
    /// Watercolor and dots (develop quality) change the image, are deterministic, and stay opaque.
    func test_painterlyVariants_develop_changePixels_deterministic_opaque() throws {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        let original = thirds(120)
        for variant in ObscureStyle.PainterlyVariant.allCases {
            let a = try XCTUnwrap(rendered(.painterly(variant), boxes: [box]),
                                  "\(variant) fill must render")
            let b = try XCTUnwrap(rendered(.painterly(variant), boxes: [box]))
            XCTAssertNotEqual(bytes(a), bytes(original), "\(variant) must change the image")
            XCTAssertEqual(bytes(a), bytes(b), "\(variant) must be deterministic")
            let px = bytes(a)
            for i in stride(from: 3, to: px.count, by: 4) where px[i] != 255 {
                XCTFail("\(variant): transparent pixel at byte \(i)"); break
            }
        }
    }

    /// The painterly radius floors (the gate rejecting a too-gentle brush).
    func test_painterlyRadii_floors() {
        XCTAssertEqual(StyleFill.watercolorRadius(maxFaceWidth: 210), 10.5, accuracy: 0.001)
        XCTAssertEqual(StyleFill.watercolorRadius(maxFaceWidth: 10), 8, accuracy: 0.001)
        XCTAssertEqual(StyleFill.dotsRadius(maxFaceWidth: 160), 10, accuracy: 0.001)
        XCTAssertEqual(StyleFill.dotsRadius(maxFaceWidth: 10), 6, accuracy: 0.001)
    }

    /// Live quality: painterly variants render as the watercolor-strength Gaussian stand-in — both
    /// variants' live renders are identical (the same stand-in), and differ from the input.
    func test_painterly_liveQuality_isGaussianStandIn() throws {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        let watercolorLive = try XCTUnwrap(rendered(.painterly(.watercolor), quality: .live, boxes: [box]))
        let dotsLive = try XCTUnwrap(rendered(.painterly(.dots), quality: .live, boxes: [box]))
        XCTAssertEqual(bytes(watercolorLive), bytes(dotsLive))
        XCTAssertNotEqual(bytes(watercolorLive), bytes(thirds(120)))
    }
```

- [ ] **Step 2: Run the tests**

```bash
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/StyleFillTests 2>&1 | tail -5
```

Expected: **TEST SUCCEEDED**, 9/9. (These branches were implemented in Task 3; if any fails, fix the painterly chain in `StyleFill.fillLayer` — the likely culprit is a missing `clampedToExtent()` before CIBloom.)

- [ ] **Step 3: Commit**

```bash
git add ios/MyClickTests/StyleFillTests.swift
git commit -m "test(styles): prove painterly watercolor/dots renders, gate floors, live gaussian stand-in"
```

---

### Task 5: Sticker glyph assets + loader

**Files:**
- Create: `ios/scripts/make-sticker-glyphs.py`
- Create (generated): `ios/MyClick/Assets.xcassets/StickerSmiley.imageset/{glyph.pdf,Contents.json}`, same for `StickerStar`, `StickerHeart`
- Create: `ios/MyClick/Recognition/StickerGlyphLoader.swift`
- Test: `ios/MyClickTests/StickerGlyphLoaderTests.swift`

**Interfaces:**
- Consumes: `ObscureStyle.StickerGlyph` (Task 1).
- Produces: `enum StickerGlyphLoader` with `static func cgImage(for glyph: ObscureStyle.StickerGlyph, side: CGFloat = 512) -> CGImage?` and `static func assetName(for glyph: ObscureStyle.StickerGlyph) -> String`. Task 7 calls `cgImage(for:)` from the obscurers; Task 13's swatches inherit it via the obscurers.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/StickerGlyphLoaderTests.swift`:

```swift
import XCTest
@testable import MyClick

final class StickerGlyphLoaderTests: XCTestCase {
    /// All three bundled vector glyphs rasterise at the requested size. (The tests run hosted in the
    /// app, so `UIImage(named:)` resolves against the app bundle's asset catalog.)
    func test_allGlyphs_rasterise() throws {
        for glyph in ObscureStyle.StickerGlyph.allCases {
            let img = try XCTUnwrap(StickerGlyphLoader.cgImage(for: glyph, side: 256),
                                    "asset \(StickerGlyphLoader.assetName(for: glyph)) missing")
            XCTAssertEqual(img.width, 256)
            XCTAssertEqual(img.height, 256)
        }
    }

    func test_assetNames() {
        XCTAssertEqual(StickerGlyphLoader.assetName(for: .smiley), "StickerSmiley")
        XCTAssertEqual(StickerGlyphLoader.assetName(for: .star), "StickerStar")
        XCTAssertEqual(StickerGlyphLoader.assetName(for: .heart), "StickerHeart")
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/StickerGlyphLoaderTests 2>&1 | tail -5
```

Expected: **build FAILURE** — `cannot find 'StickerGlyphLoader' in scope`.

- [ ] **Step 3: Write the asset generator script**

Create `ios/scripts/make-sticker-glyphs.py`:

```python
#!/usr/bin/env python3
"""Generate the three vector sticker glyph PDFs (smiley / star / heart) into the asset catalog.

Raw minimal PDFs (one page, 120x120pt, vector path content) so no external tooling is needed.
Artwork is PROVISIONAL pending the brand sprint (spec section 11) — friendly, flat, simple shapes.
Run from ios/:  python3 scripts/make-sticker-glyphs.py
"""
import json
import math
import os

K = 0.552284749831  # bezier circle constant

def circle(cx, cy, r):
    """A filled-path circle as PDF path operators (call before 'f')."""
    return (
        f"{cx+r:.2f} {cy:.2f} m "
        f"{cx+r:.2f} {cy+K*r:.2f} {cx+K*r:.2f} {cy+r:.2f} {cx:.2f} {cy+r:.2f} c "
        f"{cx-K*r:.2f} {cy+r:.2f} {cx-r:.2f} {cy+K*r:.2f} {cx-r:.2f} {cy:.2f} c "
        f"{cx-r:.2f} {cy-K*r:.2f} {cx-K*r:.2f} {cy-r:.2f} {cx:.2f} {cy-r:.2f} c "
        f"{cx+K*r:.2f} {cy-r:.2f} {cx+r:.2f} {cy-K*r:.2f} {cx+r:.2f} {cy:.2f} c "
    )

def smiley():
    ops = "1 0.84 0.31 rg " + circle(60, 60, 55) + "f "                # face disc
    ops += "0.17 0.14 0.12 rg " + circle(42, 72, 7) + "f "             # left eye
    ops += circle(78, 72, 7) + "f "                                    # right eye
    ops += "0.17 0.14 0.12 RG 7 w 1 J 1 j "                            # mouth stroke
    ops += "38 44 m 46 28 74 28 82 44 c S "
    return ops

def star():
    pts = []
    for i in range(10):
        ang = math.radians(90 + i * 36)
        r = 56 if i % 2 == 0 else 24
        pts.append((60 + r * math.cos(ang), 60 + r * math.sin(ang)))
    ops = "1 0.72 0.20 rg "
    ops += f"{pts[0][0]:.2f} {pts[0][1]:.2f} m "
    for x, y in pts[1:]:
        ops += f"{x:.2f} {y:.2f} l "
    ops += "h f "
    return ops

def heart():
    ops = "0.93 0.26 0.33 rg "
    ops += "60 18 m "                                   # bottom tip
    ops += "18 50 22 96 45 98 c "                       # left lobe up
    ops += "54 99 60 90 60 78 c "                       # into the notch
    ops += "60 90 66 99 75 98 c "                       # out of the notch
    ops += "98 96 102 50 60 18 c "                      # right lobe down
    ops += "h f "
    return ops

def write_pdf(path, content_ops):
    content = f"q {content_ops} Q".encode("ascii")
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 120] /Contents 4 0 R >>",
        b"<< /Length " + str(len(content)).encode() + b" >>\nstream\n" + content + b"\nendstream",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objs, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    xref_at = len(out)
    out += f"xref\n0 {len(objs)+1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += (f"trailer\n<< /Size {len(objs)+1} /Root 1 0 R >>\n"
            f"startxref\n{xref_at}\n%%EOF\n").encode()
    with open(path, "wb") as f:
        f.write(out)

CATALOG = os.path.join(os.path.dirname(__file__), "..", "MyClick", "Assets.xcassets")

for name, ops in [("StickerSmiley", smiley()), ("StickerStar", star()), ("StickerHeart", heart())]:
    d = os.path.join(CATALOG, f"{name}.imageset")
    os.makedirs(d, exist_ok=True)
    write_pdf(os.path.join(d, "glyph.pdf"), ops)
    with open(os.path.join(d, "Contents.json"), "w") as f:
        json.dump({
            "images": [{"filename": "glyph.pdf", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1},
            "properties": {"preserves-vector-representation": True},
        }, f, indent=2)
    print(f"wrote {d}")
```

Run it and verify:

```bash
cd ios && python3 scripts/make-sticker-glyphs.py
ls MyClick/Assets.xcassets/StickerSmiley.imageset MyClick/Assets.xcassets/StickerStar.imageset MyClick/Assets.xcassets/StickerHeart.imageset
```

Expected: each imageset lists `Contents.json glyph.pdf`. Open one PDF (`open MyClick/Assets.xcassets/StickerSmiley.imageset/glyph.pdf`) and eyeball: a yellow smiley on a transparent page.

- [ ] **Step 4: Write the loader**

Create `ios/MyClick/Recognition/StickerGlyphLoader.swift`:

```swift
import UIKit
import CoreGraphics

/// Rasterises the bundled VECTOR sticker glyphs (asset-catalog PDFs, generated by
/// `ios/scripts/make-sticker-glyphs.py`) to a CGImage at the size the sticker decoration needs.
/// Returns nil when the asset is missing from the bundle — the caller logs loud and ships FILL-ONLY:
/// the anonymity guarantee is the blur underneath, never the artwork (spec section 3.3).
enum StickerGlyphLoader {
    static func assetName(for glyph: ObscureStyle.StickerGlyph) -> String {
        switch glyph {
        case .smiley: return "StickerSmiley"
        case .star:   return "StickerStar"
        case .heart:  return "StickerHeart"
        }
    }

    /// Rasterise at `side` x `side` px (scale 1 — the caller composites in pixel space).
    static func cgImage(for glyph: ObscureStyle.StickerGlyph, side: CGFloat = 512) -> CGImage? {
        guard side > 0, let ui = UIImage(named: assetName(for: glyph)) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .image { _ in ui.draw(in: CGRect(x: 0, y: 0, width: side, height: side)) }
        return rendered.cgImage
    }
}
```

- [ ] **Step 5: Run the test to verify it passes**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/StickerGlyphLoaderTests 2>&1 | tail -5
```

Expected: **TEST SUCCEEDED**, 2/2.

- [ ] **Step 6: Commit**

```bash
git add ios/scripts/make-sticker-glyphs.py ios/MyClick/Assets.xcassets/StickerSmiley.imageset \
        ios/MyClick/Assets.xcassets/StickerStar.imageset ios/MyClick/Assets.xcassets/StickerHeart.imageset \
        ios/MyClick/Recognition/StickerGlyphLoader.swift ios/MyClickTests/StickerGlyphLoaderTests.swift
git commit -m "feat(styles): bundled vector sticker glyphs (smiley/star/heart) + rasterising loader"
```

---

### Task 6: Sticker glyph decoration

**Files:**
- Modify: `ios/MyClick/Recognition/StyleFill.swift`
- Test: `ios/MyClickTests/StickerDecorationTests.swift`

**Interfaces:**
- Consumes: `StyleFill` (Task 3).
- Produces: `StyleFill.decorateSticker(over: CIImage, boxes: [CGRect], glyphImage: CGImage?, imageHeight: CGFloat, extent: CGRect) -> CIImage`. Task 7 calls it from both obscurers after the mask blend, at `.develop` quality only. The glyph image is a PARAMETER (resolved by the obscurer via `StickerGlyphLoader`) so tests inject their own.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/StickerDecorationTests.swift`:

```swift
import XCTest
import CoreImage
import CoreGraphics
@testable import MyClick

final class StickerDecorationTests: XCTestCase {
    /// A solid mid-grey canvas, so any composited glyph pixel is detectable.
    private func grey(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// A solid red square "glyph" (opaque), injected in place of the bundled asset.
    private func redGlyph(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return px
    }

    /// The glyph lands over the head box: the box centre turns red, a far corner stays grey.
    func test_decorate_compositesGlyphOverBox() throws {
        let side = 200
        let canvas = CIImage(cgImage: grey(side))
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let box = CGRect(x: 60, y: 60, width: 80, height: 80)   // top-left origin, centre (100,100)
        let out = StyleFill.decorateSticker(over: canvas, boxes: [box], glyphImage: redGlyph(64),
                                            imageHeight: CGFloat(side), extent: extent)
        let img = try XCTUnwrap(sharedObscurerContext.createCGImage(out, from: extent))
        let centre = pixel(img, 100, 100)
        XCTAssertGreaterThan(centre[0], 200, "box centre must be glyph-red")
        XCTAssertLessThan(centre[1], 80, "box centre must be glyph-red, not grey")
        let corner = pixel(img, 5, 5)
        XCTAssertEqual(corner[0], corner[1], accuracy: 3)   // still grey (r == g)
    }

    /// A nil glyph returns the input UNCHANGED — the guarantee never rests on artwork.
    func test_decorate_nilGlyph_returnsInputUnchanged() throws {
        let side = 100
        let canvas = CIImage(cgImage: grey(side))
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let out = StyleFill.decorateSticker(over: canvas, boxes: [CGRect(x: 20, y: 20, width: 40, height: 40)],
                                            glyphImage: nil, imageHeight: CGFloat(side), extent: extent)
        let img = try XCTUnwrap(sharedObscurerContext.createCGImage(out, from: extent))
        XCTAssertEqual(pixel(img, 40, 40), pixel(grey(side), 40, 40))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/StickerDecorationTests 2>&1 | tail -5
```

Expected: **build FAILURE** — `type 'StyleFill' has no member 'decorateSticker'`.

- [ ] **Step 3: Implement**

Append inside `enum StyleFill` in `ios/MyClick/Recognition/StyleFill.swift`:

```swift
    // MARK: sticker decoration (spec section 3.3 — the glyph is decoration; the blur is the guarantee)

    /// How much of the head box's larger dimension the glyph spans.
    static let stickerGlyphBoxFraction: CGFloat = 0.9
    /// The slight alternating rotation (radians) that keeps a row of stickers looking hand-placed.
    static let stickerTiltRadians: CGFloat = 8 * .pi / 180

    /// Composite the sticker glyph OVER the already-masked composite, one glyph per face box, with a
    /// slight alternating tilt. DECORATION ONLY: a nil `glyphImage` (missing asset) returns the input
    /// UNCHANGED — the photo is still anonymised by the fill underneath; the caller logs the miss.
    /// `boxes` are top-left-origin pixel rects (the obscurer's convention); CoreImage is bottom-left,
    /// so Y flips here exactly as it does for the masks.
    static func decorateSticker(over composited: CIImage, boxes: [CGRect], glyphImage: CGImage?,
                                imageHeight: CGFloat, extent: CGRect) -> CIImage {
        guard let glyphImage, glyphImage.width > 0 else { return composited }
        let glyph = CIImage(cgImage: glyphImage)
        var out = composited
        for (i, box) in boxes.enumerated() {
            let ciBox = CGRect(x: box.minX, y: imageHeight - box.maxY,
                               width: box.width, height: box.height)
            let side = max(ciBox.width, ciBox.height) * stickerGlyphBoxFraction
            guard side > 0 else { continue }
            let scale = side / CGFloat(glyphImage.width)
            let tilt = (i % 2 == 0 ? 1.0 : -1.0) * stickerTiltRadians
            // Applied right-to-left to a glyph pixel: scale to `side`, centre on the origin, tilt,
            // then translate the centre onto the box centre.
            let transform = CGAffineTransform(translationX: ciBox.midX, y: ciBox.midY)
                .rotated(by: tilt)
                .translatedBy(x: -side / 2, y: -side / 2)
                .scaledBy(x: scale, y: scale)
            out = glyph.transformed(by: transform)
                .applyingFilter("CISourceOverCompositing",
                                parameters: [kCIInputBackgroundImageKey: out])
                .cropped(to: extent)
        }
        return out
    }
```

- [ ] **Step 4: Run the test to verify it passes**

Same command as Step 2. Expected: **TEST SUCCEEDED**, 2/2.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Recognition/StyleFill.swift ios/MyClickTests/StickerDecorationTests.swift
git commit -m "feat(styles): sticker glyph decoration composited over the anonymity fill (nil glyph = fill-only)"
```

---

### Task 7: Wire the style through `ImageObscuring`, `EllipseObscurer`, `SegmentationObscurer`

**Files:**
- Modify: `ios/MyClick/Recognition/ObscurerSupport.swift` (the `ImageObscuring` protocol, lines ~13-15)
- Modify: `ios/MyClick/Recognition/EllipseObscurer.swift` (the `obscure` method, lines ~39-62)
- Modify: `ios/MyClick/Recognition/SegmentationObscurer.swift` (the `obscure`/`render` methods)
- Test: `ios/MyClickTests/ObscurerStyleRenderTests.swift`

**Interfaces:**
- Consumes: `ObscureStyle`, `StyleFill`, `StickerGlyphLoader`, `AppSettings.storedObscureStyle`.
- Produces: the NEW protocol requirement `func obscure(_ image: CGImage, blurring boxes: [CGRect], style: ObscureStyle, quality: StyleFill.Quality) -> CGImage?` plus extension conveniences `obscure(_:blurring:)` (stored app default, `.develop`) and `obscure(_:blurring:style:)` (`.develop`). Every existing 2-arg call site in the app keeps compiling and now renders the app default. Tasks 9-11 call the 4-arg and 3-arg forms.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/ObscurerStyleRenderTests.swift`:

```swift
import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// End-to-end render coverage for the STYLE-parameterised obscurers: for every style the face-box
/// centre changes and a far-outside pixel is untouched (the mask machinery is style-independent).
final class ObscurerStyleRenderTests: XCTestCase {
    private func halves(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side / 2, height: side))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: side / 2, y: 0, width: side / 2, height: side))
        return ctx.makeImage()!
    }

    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return px
    }

    private struct AllWhiteSegmenter: PersonSegmenting {
        func silhouetteMask(for image: CGImage) -> CIImage? {
            CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    private var everyStyle: [ObscureStyle] {
        ObscureStyle.MosaicVariant.allCases.map { .mosaic($0) }
            + ObscureStyle.PainterlyVariant.allCases.map { .painterly($0) }
            + ObscureStyle.StickerGlyph.allCases.map { .sticker($0) }
    }

    /// EllipseObscurer: every style obscures the box centre and leaves the far outside untouched.
    func test_ellipse_everyStyle_obscuresCentre_preservesOutside() throws {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        for style in everyStyle {
            let out = try XCTUnwrap(
                EllipseObscurer().obscure(img, blurring: [box], style: style, quality: .develop),
                "\(style.token) must render")
            XCTAssertNotEqual(pixel(out, 50, 50), pixel(img, 50, 50), "\(style.token): centre must change")
            XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5), "\(style.token): outside must be untouched")
        }
    }

    /// SegmentationObscurer: same guarantee through the silhouette path.
    func test_segmentation_everyStyle_obscuresCentre_preservesOutside() throws {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        for style in everyStyle {
            let out = try XCTUnwrap(
                SegmentationObscurer(segmenter: AllWhiteSegmenter())
                    .obscure(img, blurring: [box], style: style, quality: .develop),
                "\(style.token) must render")
            XCTAssertNotEqual(pixel(out, 50, 50), pixel(img, 50, 50), "\(style.token): centre must change")
        }
    }

    /// The 2-arg compatibility form renders the STORED app default — with nothing stored, factory
    /// mosaic square — and behaves identically to the explicit call.
    func test_twoArgCompatibility_rendersStoredAppDefault() throws {
        let img = halves(100)
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        let viaDefault = try XCTUnwrap(EllipseObscurer().obscure(img, blurring: [box]))
        XCTAssertNotEqual(pixel(viaDefault, 50, 50), pixel(img, 50, 50))
    }

    /// Empty box set stays a passthrough for the styled form too.
    func test_emptyBoxes_passthrough() throws {
        let img = halves(40)
        let out = try XCTUnwrap(EllipseObscurer().obscure(img, blurring: [],
                                                          style: .painterly(.dots), quality: .develop))
        XCTAssertEqual(pixel(out, 5, 5), pixel(img, 5, 5))
        XCTAssertEqual(pixel(out, 30, 30), pixel(img, 30, 30))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ObscurerStyleRenderTests 2>&1 | tail -5
```

Expected: **build FAILURE** — extra arguments `style:`/`quality:` in call.

- [ ] **Step 3: Change the protocol**

In `ios/MyClick/Recognition/ObscurerSupport.swift`, replace the `ImageObscuring` protocol declaration (currently lines 13-15):

```swift
/// The obscure contract every obscurer conforms to: render the given face regions (top-left pixel
/// coords) in the given STYLE at the given render QUALITY, and return a new image. Everything
/// outside the boxes is preserved byte-for-byte. An empty box set returns the input unchanged.
/// Fail-closed is the caller's responsibility (it passes every box it could not positively confirm
/// as a match). The style is the FILL only (Obscure Styles v2): the mask / feather / decision
/// machinery is identical across styles.
protocol ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage?
}

extension ImageObscuring {
    /// App-default convenience: the STORED app-default style at develop quality. Every pre-styles
    /// call site keeps compiling through this and now renders the app default (factory: mosaic
    /// square — the retired Gaussian is unreachable).
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        obscure(image, blurring: boxes, style: AppSettings.storedObscureStyle(), quality: .develop)
    }

    /// Explicit-style convenience at develop quality (the Light Table / capture / Mode B form).
    func obscure(_ image: CGImage, blurring boxes: [CGRect], style: ObscureStyle) -> CGImage? {
        obscure(image, blurring: boxes, style: style, quality: .develop)
    }
}
```

- [ ] **Step 4: Update `EllipseObscurer`**

In `ios/MyClick/Recognition/EllipseObscurer.swift`, replace the whole `func obscure(_:blurring:)` body (lines ~39-62) with the styled form:

```swift
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        guard !boxes.isEmpty else { return image }
        let width = image.width, height = image.height
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let base = CIImage(cgImage: image)

        guard let mask = featheredEllipseMask(for: boxes, imageHeight: CGFloat(height), extent: extent) else {
            return nil   // fail-closed: never return the clear original when we cannot build the mask
        }

        // THE PLUGGABLE FILL (Obscure Styles v2): the style renders the full-frame obscured layer the
        // mask blends in — the shape (mask + outward feather) is unchanged. Nil fill -> nil (fail-closed).
        guard let fill = StyleFill.fillLayer(style: style, quality: quality, base: base,
                                             extent: extent, boxes: boxes, config: config) else {
            return nil
        }

        var composited = fill.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])

        // Sticker decoration (develop only — the live preview shows the guarantee blur without the
        // glyph). A missing asset logs loud and ships fill-only: the guarantee never rests on artwork.
        if case .sticker(let glyph) = style, quality == .develop {
            let glyphImage = StickerGlyphLoader.cgImage(for: glyph)
            if glyphImage == nil {
                print("[Obscure] sticker glyph asset '\(StickerGlyphLoader.assetName(for: glyph))' missing — rendering fill-only (anonymity unaffected)")
            }
            composited = StyleFill.decorateSticker(over: composited, boxes: boxes,
                                                   glyphImage: glyphImage,
                                                   imageHeight: CGFloat(height), extent: extent)
        }

        // Heap-backed (not GPU/IOSurface-backed) — the burst-memory fix; see `renderObscured` in ObscurerSupport.
        return renderObscured(composited, from: extent)
    }
```

(The old `let radius = obscureRadii(...)` + `CIGaussianBlur` lines are deleted; `featheredEllipseMask` still uses `obscureRadii(...).feather`, unchanged.)

- [ ] **Step 5: Update `SegmentationObscurer`**

In `ios/MyClick/Recognition/SegmentationObscurer.swift`:

(a) Replace `func obscure(_:blurring:)` (lines ~58-67) with:

```swift
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        let dilation = Self.silhouetteDilationRadius(imageWidth: CGFloat(image.width),
                                                     imageHeight: CGFloat(image.height),
                                                     safetyMargin: silhouetteDilationSafetyMargin)
        return render(image, blurring: boxes, dilation: dilation, style: style, quality: quality)
    }
```

(b) Change the private `render` signature (line ~72) to
`private func render(_ image: CGImage, blurring boxes: [CGRect], dilation: Double, style: ObscureStyle, quality: StyleFill.Quality) -> CGImage?`
and inside it:
  - change ALL FOUR fallback calls from `fallback.obscure(image, blurring: boxes)` to `fallback.obscure(image, blurring: boxes, style: style, quality: quality)` (the style must survive the fallback chain — a segmentation failure must not silently change the look);
  - replace the fill block

```swift
        let blurred = base.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radii.blur])
            .cropped(to: extent)

        let composited = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])
```

with

```swift
        // THE PLUGGABLE FILL (Obscure Styles v2): the style renders the layer the mask blends in;
        // the silhouette / head-region / union / outward-feather machinery above is unchanged.
        guard let fill = StyleFill.fillLayer(style: style, quality: quality, base: base,
                                             extent: extent, boxes: boxes, config: config) else {
            return fallback.obscure(image, blurring: boxes, style: style, quality: quality)
        }

        var composited = fill.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])

        if case .sticker(let glyph) = style, quality == .develop {
            let glyphImage = StickerGlyphLoader.cgImage(for: glyph)
            if glyphImage == nil {
                print("[Obscure] sticker glyph asset '\(StickerGlyphLoader.assetName(for: glyph))' missing — rendering fill-only (anonymity unaffected)")
            }
            composited = StyleFill.decorateSticker(over: composited, boxes: boxes,
                                                   glyphImage: glyphImage,
                                                   imageHeight: h, extent: extent)
        }
```

  - the `let radii = obscureRadii(for: boxes, config: config)` line STAYS (the feather below it still reads `radii.feather`); only the `radii.blur` consumer is gone.

(c) Update the DEBUG test seam `renderForCoverageTest` (lines ~151-158) to thread a fixed style:

```swift
    #if DEBUG
    func renderForCoverageTest(_ image: CGImage, blurring boxes: [CGRect], forcedDilation: Double) -> CGImage? {
        render(image, blurring: boxes, dilation: forcedDilation,
               style: AppSettings.storedObscureStyle(), quality: .develop)
    }
    #endif
```

- [ ] **Step 6: Build + run the FULL obscurer test surface**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ObscurerStyleRenderTests \
  -only-testing:MyClickTests/EllipseObscurerTests \
  -only-testing:MyClickTests/SegmentationObscurerTests \
  -only-testing:MyClickTests/ObscurerShapeTests \
  -only-testing:MyClickTests/SegmentationDownscaleCoverageTests 2>&1 | tail -8
```

Expected: **TEST SUCCEEDED.** The pre-existing suites pass unchanged: their 2-arg calls go through the compatibility extension (stored default = factory mosaic square) and their assertions are "changed / unchanged", which every style satisfies.

- [ ] **Step 7: Commit**

```bash
git add ios/MyClick/Recognition/ObscurerSupport.swift ios/MyClick/Recognition/EllipseObscurer.swift \
        ios/MyClick/Recognition/SegmentationObscurer.swift ios/MyClickTests/ObscurerStyleRenderTests.swift
git commit -m "feat(styles): pluggable style fill in both obscurers — mask/feather machinery unchanged, gaussian fill removed"
```

---

### Task 8: Provenance vocabulary — stamp, sidecar, store, report

**Files:**
- Modify: `ios/MyClick/Provenance/ProvenanceStamp.swift`
- Modify: `ios/MyClick/Store/Pocket/PocketJournal.swift` (`PocketRecord`, lines ~57-93)
- Modify: `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (`putUndecided` ~line 82, `update` ~line 216, `PocketItem` ~line 367, `loadAll`'s `PocketItem(...)` construction ~line 137)
- Modify: `ios/MyClick/Settings/ProvenanceReportView.swift` (line ~80)
- Test: extend `ios/MyClickTests/Provenance/ProvenanceStampTests.swift`

**Interfaces:**
- Consumes: `ObscureStyle.legacyToken` (Task 1).
- Produces: `ProvenanceStamp.style: String` (encode key `"style"`; decode absent -> `"gaussian"`); `static let legacyStyleToken`; `PocketRecord.styleToken: String?`; `putUndecided(original:render:faces:mode:clickRefs:styleToken:)`; `update(_:render:faces:styleToken:)` (nil = leave unchanged); `PocketItem.styleToken: String?`. Tasks 9-10 pass tokens through these.

- [ ] **Step 1: Write the failing tests**

Append to `ios/MyClickTests/Provenance/ProvenanceStampTests.swift` (inside the class):

```swift
    /// The stamp carries the obscure-style vocabulary token and round-trips it.
    func test_style_roundTrips() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 1, obscured: 2, timestamp: Date(), appVersion: "1")
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertEqual(decoded.style, "mosaic.square")
    }

    /// A PRE-STYLES token (no "style" key) decodes as the legacy Gaussian — old photos keep a name.
    func test_absentStyle_decodesAsLegacyGaussian() throws {
        let legacy = """
        {"app":"1","clicks":[],"kept":1,"mode":"c","obscured":0,"ts":"2026-06-01T10:00:00Z","v":1}
        """
        let decoded = try XCTUnwrap(ProvenanceStamp(token: legacy))
        XCTAssertEqual(decoded.style, "gaussian")
        XCTAssertEqual(decoded.style, ProvenanceStamp.legacyStyleToken)
    }

    /// Assembly from a pocket record: styleToken flows through; a legacy nil token stamps legacy.
    func test_fromRecord_styleTokenFlows_nilIsLegacy() {
        var record = PocketRecord(
            id: UUID(), state: .undecided, createdAt: Date(), decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: Data(), originalBlob: "o", renderBlob: "r", thumbnailBlob: nil,
            faces: [], displayOrder: nil, mode: "c", clickRefs: nil)
        XCTAssertEqual(ProvenanceStamp.from(record: record, appVersion: "1").style, "gaussian")
        record.styleToken = "sticker.heart"
        XCTAssertEqual(ProvenanceStamp.from(record: record, appVersion: "1").style, "sticker.heart")
    }
```

- [ ] **Step 2: Run to verify failure**

```bash
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ProvenanceStampTests 2>&1 | tail -5
```

Expected: **build FAILURE** — extra argument `style:` / no member `styleToken`.

- [ ] **Step 3: Implement**

(a) `ios/MyClick/Provenance/ProvenanceStamp.swift`:

- Add after `static let currentSchemaVersion = 1`:

```swift
    /// The legacy style vocabulary value: photos developed BEFORE Obscure Styles v2 were Gaussian-
    /// blurred; their stamps have no "style" key and decode as this. Kept so old photos always
    /// resolve to a name (spec section 1). Never written by new develops.
    static let legacyStyleToken = ObscureStyle.legacyToken
```

- Add the stored property after `let mode: Mode`:

```swift
    /// The obscure-style vocabulary token the render was developed in (e.g. "mosaic.square");
    /// `legacyStyleToken` for pre-styles photos. Identity-free — a look, not a person.
    let style: String
```

- Update the memberwise init to
`init(schemaVersion: Int = currentSchemaVersion, mode: Mode, style: String = ProvenanceStamp.legacyStyleToken, clickIDs: [UUID], kept: Int, obscured: Int, timestamp: Date, appVersion: String)`
and assign `self.style = style` (existing call sites without `style:` keep compiling via the default; both production assembly points get explicit values below).

- In `encode()`, add to the `obj` dictionary: `"style": style,`

- In `init?(token:)`, before `self.init(...)` add `let style = (obj["style"] as? String) ?? Self.legacyStyleToken` and pass `style: style` into the `self.init(...)` call.

- In `static func from(record:appVersion:)`, pass the token through:

```swift
        return ProvenanceStamp(mode: mode, style: record.styleToken ?? Self.legacyStyleToken,
                               clickIDs: record.clickRefs ?? [],
                               kept: kept, obscured: obscured,
                               timestamp: record.createdAt, appVersion: appVersion)
```

(b) `ios/MyClick/Store/Pocket/PocketJournal.swift` — add to `PocketRecord` after `var clickRefs: [UUID]? = nil`:

```swift
    /// The obscure-style vocabulary token the CURRENT render blob was rendered in (Obscure Styles
    /// v2) — the source of the provenance stamp's `style`. OPTIONAL so legacy sidecars decode
    /// cleanly: nil is a pre-styles record whose develop stamps the legacy Gaussian token.
    /// Privacy-inert (a look, not a person), riding inside the already-encrypted sidecar.
    var styleToken: String? = nil
```

(c) `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift`:

- `putUndecided` signature (line ~82) becomes:

```swift
    func putUndecided(original: CGImage, render: CGImage, faces: [FaceRecord],
                      mode: String? = nil, clickRefs: [UUID]? = nil,
                      styleToken: String? = nil) throws -> UUID {
```

and the `PocketRecord(...)` construction inside it gains `styleToken: styleToken` (after `clickRefs: clickRefs`).

- `update` (line ~216) becomes:

```swift
    func update(_ id: UUID, render: CGImage, faces: [FaceRecord], styleToken: String? = nil) throws {
```

and before `try journal.upsert(record)` add:

```swift
        if let styleToken { record.styleToken = styleToken }   // nil = leave the recorded style unchanged
```

- `PocketItem` (line ~367) gains `var styleToken: String? = nil` after `var clickRefs: [UUID]? = nil`.

- The `PocketItem(...)` construction in `loadAll` (line ~137) gains `styleToken: record.styleToken` after `clickRefs: record.clickRefs`.

(d) `ios/MyClick/Settings/ProvenanceReportView.swift` line 80 — replace

```swift
                                Text("Kept \(stamp.kept) · Obscured \(stamp.obscured)")
```

with

```swift
                                Text("Kept \(stamp.kept) · Obscured \(stamp.obscured) · \(ObscureStyle.displayName(forToken: stamp.style))")
```

- [ ] **Step 4: Run the provenance suites**

```bash
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ProvenanceStampTests \
  -only-testing:MyClickTests/ProvenanceWriterReaderTests \
  -only-testing:MyClickTests/ProvenanceStampAssemblyTests \
  -only-testing:MyClickTests/ProvenanceReportTests 2>&1 | tail -6
```

Expected: **TEST SUCCEEDED** (existing suites round-trip; the new field has a tolerant default).

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Provenance/ProvenanceStamp.swift ios/MyClick/Store/Pocket/PocketJournal.swift \
        ios/MyClick/Store/Pocket/EncryptedPocketStore.swift ios/MyClick/Settings/ProvenanceReportView.swift \
        ios/MyClickTests/Provenance/ProvenanceStampTests.swift
git commit -m "feat(styles): provenance style vocabulary — stamp field, sidecar styleToken, legacy gaussian for old photos"
```

---

### Task 9: Thread the style through capture, live viewfinder, and Mode B

**Files:**
- Modify: `ios/MyClick/Recognition/FrameProcessor.swift`
- Modify: `ios/MyClick/Viewfinder/ViewfinderModel.swift` (`buildPipelines` ~line 697, `runObscurePass` ~line 1445, `resolveAndPersist` ~line 1508, `persistToPocket` ~line 1609)
- Modify: `ios/MyClick/ModeB/ModeBImporter.swift` (`computeSeal` ~line 240, its call ~line 172, `persist` ~line 260)
- Modify: `ios/MyClick/Review/LightTable/LightTableSession.swift` (`appendPersisted` ~line 191)
- Modify: `ios/MyClick/Review/LightTable/LightTableFrame.swift`
- Test: `ios/MyClickTests/FrameProcessorStyleTests.swift`

**Interfaces:**
- Consumes: everything above.
- Produces: `FrameProcessor.init(pipeline:obscurer:liveStyle:)` (`liveStyle: ObscureStyle = .factoryDefault`); `LightTableSession.appendPersisted(id:render:state:createdAt:faces:displayOrder:styleToken:)` (`styleToken: String? = nil`); `LightTableFrame.styleToken: String?`. Task 10 reads `LightTableFrame.styleToken`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/FrameProcessorStyleTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

/// The live path renders at LIVE quality in the processor's configured style — proven with a
/// recording fake obscurer (no Vision, no camera).
final class FrameProcessorStyleTests: XCTestCase {
    private final class RecordingObscurer: ImageObscuring {
        var seen: [(style: ObscureStyle, quality: StyleFill.Quality)] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seen.append((style, quality))
            return image
        }
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// `obscureOnly` (the throttled between-detections render) uses the processor's liveStyle at
    /// `.live` quality.
    func test_obscureOnly_usesLiveStyle_atLiveQuality() {
        let recorder = RecordingObscurer()
        let processor = FrameProcessor(pipeline: DefaultRecognitionPipeline(threshold: 0.4),
                                       obscurer: recorder,
                                       liveStyle: .mosaic(.hex))
        _ = processor.obscureOnly(blank(32), blurring: [CGRect(x: 4, y: 4, width: 8, height: 8)])
        XCTAssertEqual(recorder.seen.count, 1)
        XCTAssertEqual(recorder.seen[0].style, .mosaic(.hex))
        XCTAssertEqual(recorder.seen[0].quality, .live)
    }
}
```

- [ ] **Step 2: Run to verify failure**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/FrameProcessorStyleTests 2>&1 | tail -5
```

Expected: **build FAILURE** — extra argument `liveStyle:` in call.

Also make `StyleFill.Quality` equatable for the assertion: in `StyleFill.swift` change `enum Quality { case live, develop }` to `enum Quality: Equatable { case live, develop }` (enums without payloads are already Equatable; the explicit conformance is free and documents the test contract).

- [ ] **Step 3: `FrameProcessor`**

In `ios/MyClick/Recognition/FrameProcessor.swift`:

```swift
struct FrameProcessor {
    let pipeline: RecognitionPipeline
    let obscurer: ImageObscuring
    /// The style the LIVE preview renders (Obscure Styles v2) — the stored app default, re-sourced at
    /// camera open exactly like the match threshold (`buildPipelines`). Rendered at `.live` quality:
    /// square/hex mosaic native; crystal/painterly/sticker degrade to deterministic same-cost
    /// stand-ins (see StyleFill.Quality). The SAVED photo always renders the true style at `.develop`.
    let liveStyle: ObscureStyle
    private let engine: RecognitionEngine

    init(pipeline: RecognitionPipeline, obscurer: ImageObscuring,
         liveStyle: ObscureStyle = .factoryDefault) {
        self.pipeline = pipeline
        self.obscurer = obscurer
        self.liveStyle = liveStyle
        self.engine = RecognitionEngine(pipeline: pipeline)
    }
```

and change the two obscure calls:
- in `process`: `guard let out = obscurer.obscure(image, blurring: blurBoxes, style: liveStyle, quality: .live) else { return nil }`
- in `obscureOnly`: `obscurer.obscure(image, blurring: boxes, style: liveStyle, quality: .live)`

- [ ] **Step 4: `ViewfinderModel`**

(a) `buildPipelines` (line ~697):

```swift
        let processor = FrameProcessor(pipeline: pipeline, obscurer: EllipseObscurer(),
                                       liveStyle: AppSettings.storedObscureStyle())
```

(b) `runObscurePass` (line ~1445): immediately before the `guard let frame = item.original, ...` line add

```swift
            // The style this capture DEVELOPS in — read once so the render and the persisted
            // styleToken can never disagree (a Settings flip mid-burst affects the NEXT capture).
            let captureStyle = AppSettings.storedObscureStyle()
```

and change the guard's obscure call to

```swift
                  let render = self.captureObscurer.obscure(frame, blurring: item.blurRects,
                                                            style: captureStyle, quality: .develop) else {
```

then change the tail call to

```swift
            await self.resolveAndPersist(id: captureID, item: item, ms: ms, render: render, thumb: thumb,
                                         styleToken: captureStyle.token)
```

(c) `resolveAndPersist` (line ~1508): signature gains `styleToken: String`:

```swift
    private func resolveAndPersist(id captureID: UUID, item: ReviewItem, ms: Int, render: CGImage,
                                   thumb: CGImage?, styleToken: String) async {
```

and its persist call becomes

```swift
        await self.persistToPocket(item, render: render, releasingTrayOriginalFor: captureID,
                                   styleToken: styleToken)
```

(d) `persistToPocket` (line ~1609): signature gains `styleToken: String`:

```swift
    private func persistToPocket(_ item: ReviewItem, render: CGImage,
                                 releasingTrayOriginalFor captureID: UUID,
                                 styleToken: String) async {
```

inside the detached task change `putUndecided` to

```swift
                return try store.putUndecided(original: original, render: render, faces: faces,
                                              mode: ProvenanceStamp.Mode.capture.rawValue,
                                              clickRefs: clickIDs, styleToken: styleToken)
```

and the append to

```swift
        session.appendPersisted(id: writtenID, render: render, faces: faces, styleToken: styleToken)
```

(NOTE: `appendPersisted`'s parameter order puts `styleToken` LAST — see step 6 — so a labeled call compiles regardless of the defaulted middle params.)

- [ ] **Step 5: `ModeBImporter`**

(a) In `run(...)`, directly before the per-image loop (next to where `clickIDs` is resolved for `persist`), add:

```swift
        // The style this BATCH develops in — read once at batch start so an 800-photo school import
        // renders uniformly even if Settings changes mid-import.
        let style = AppSettings.storedObscureStyle()
```

(b) `computeSeal` (line ~240) signature gains the style:

```swift
    private nonisolated static func computeSeal(_ image: CGImage, roster: [EnrolledPerson],
                                                recognizer: StillRecognizing, obscurer: ImageObscuring,
                                                style: ObscureStyle) -> Sealable? {
```

and its obscure call becomes

```swift
        guard let render = obscurer.obscure(image, blurring: item.blurRects,
                                            style: style, quality: .develop) else {
```

(c) The detached call site (line ~172) becomes:

```swift
                let sealable = await Task.detached(priority: .userInitiated) {
                    Self.computeSeal(image, roster: roster, recognizer: recognizer,
                                     obscurer: obscurer, style: style)
                }.value
```

(d) `persist` (line ~260) gains `styleToken: String`:

```swift
    private func persist(_ sealable: Sealable, original: CGImage, clickIDs: [UUID],
                         styleToken: String) async -> Bool {
```

its `putUndecided` gains `styleToken: styleToken` (after `clickRefs: clickIDs`), its `appendPersisted` becomes
`session.appendPersisted(id: id, render: sealable.render, faces: sealable.faces, styleToken: styleToken)`,
and the call site (line ~179) becomes
`if let sealable, await persist(sealable, original: image, clickIDs: clickIDs, styleToken: style.token) {`.

- [ ] **Step 6: `LightTableSession.appendPersisted` + `LightTableFrame`**

(a) `ios/MyClick/Review/LightTable/LightTableFrame.swift`: add after `var contributingClickIDs: [UUID]`:

```swift
    /// The obscure-style token the persisted render is in (nil = pre-styles legacy). Surfaced from
    /// the sidecar so the session's per-photo style map survives a relaunch.
    var styleToken: String?
```

and in `init(_ item: PocketItem)` add `styleToken = item.styleToken` alongside the other assignments.

(b) `ios/MyClick/Review/LightTable/LightTableSession.swift` `appendPersisted` (line ~191):

```swift
    func appendPersisted(id: UUID, render: CGImage, state: PocketState = .undecided,
                         createdAt: Date = Date(), faces: [FaceRecord] = [],
                         displayOrder: Double? = nil, styleToken: String? = nil) {
        let order = displayOrder
            ?? PocketOrder.appendOrder(after: frames.map(\.displayOrder), now: createdAt.timeIntervalSince1970)
        let item = PocketItem(id: id, thumbnail: EncryptedPocketStore.thumbnail(of: render), state: state,
                              createdAt: createdAt, faces: faces, displayOrder: order,
                              styleToken: styleToken)
        frames.append(LightTableFrame(item))
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
    }
```

(NOTE: `PocketItem`'s memberwise init — `clickRefs` is defaulted, so the labeled `styleToken:` argument after `displayOrder:` compiles.)

- [ ] **Step 7: Build + run the touched suites**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/FrameProcessorStyleTests \
  -only-testing:MyClickTests/FrameProcessorTests \
  -only-testing:MyClickTests/ModeBImporterTests \
  -only-testing:MyClickTests/LightTableSessionTests 2>&1 | tail -6
```

Expected: **TEST SUCCEEDED** (existing suites unaffected — new params are defaulted or threaded).

- [ ] **Step 8: Commit**

```bash
git add ios/MyClick/Recognition/FrameProcessor.swift ios/MyClick/Recognition/StyleFill.swift \
        ios/MyClick/Viewfinder/ViewfinderModel.swift ios/MyClick/ModeB/ModeBImporter.swift \
        ios/MyClick/Review/LightTable/LightTableSession.swift ios/MyClick/Review/LightTable/LightTableFrame.swift \
        ios/MyClickTests/FrameProcessorStyleTests.swift
git commit -m "feat(styles): thread the effective style through capture, live viewfinder (live quality), and Mode B"
```

---

### Task 10: Per-photo style on `LightTableSession`

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableSession.swift`
- Test: `ios/MyClickTests/LightTable/LightTableSessionStyleTests.swift`

**Interfaces:**
- Consumes: Tasks 7-9.
- Produces: `LightTableSession.styleOverrides: [UUID: ObscureStyle]` (`@Published private(set)`); `func effectiveStyle(for id: UUID) -> ObscureStyle`; `@discardableResult func setStyleOverride(_ style: ObscureStyle?, for id: UUID) -> Bool`; `applyFaceFix(id:render:faces:styleToken:)` (defaulted). Tasks 11-12 call `effectiveStyle` / `setStyleOverride`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/LightTable/LightTableSessionStyleTests.swift`. Mirror the construction idiom used by the existing `ios/MyClickTests/LightTable/LightTableSessionTests.swift` (an `EncryptedPocketStore` on a temp directory + an injected `UserDefaults` suite — copy its `makeStore()`/setup helper verbatim if present; the test below shows the full standalone form):

```swift
import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

@MainActor
final class LightTableSessionStyleTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!

    private final class RecordingObscurer: ImageObscuring {
        var seenStyles: [ObscureStyle] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenStyles.append(style)
            return image
        }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableSessionStyleTests")
        defaults.removePersistentDomain(forName: "LightTableSessionStyleTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-style-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableSessionStyleTests")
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

    private func makeSession(obscurer: RecordingObscurer) throws -> (LightTableSession, EncryptedPocketStore, UUID) {
        let store = try EncryptedPocketStore(directory: storeDir)
        let img = blank(64)
        let face = FaceRecord(rect: CGRect(x: 10, y: 10, width: 20, height: 20),
                              isMatch: false, isHidden: true)
        let id = try store.putUndecided(original: img, render: img, faces: [face])
        let session = LightTableSession(store: store, obscurer: obscurer, defaults: defaults)
        try session.load()
        return (session, store, id)
    }

    /// No override + no persisted token -> the stored app default.
    func test_effectiveStyle_defaultsToAppDefault() throws {
        let (session, _, id) = try makeSession(obscurer: RecordingObscurer())
        XCTAssertEqual(session.effectiveStyle(for: id), AppSettings.storedObscureStyle(defaults: defaults))
        XCTAssertEqual(session.effectiveStyle(for: id), .mosaic(.square))
    }

    /// Setting an override re-renders in that style, persists the token, and effectiveStyle reflects it.
    func test_setStyleOverride_reRenders_persists_andSticks() throws {
        let recorder = RecordingObscurer()
        let (session, store, id) = try makeSession(obscurer: recorder)
        XCTAssertTrue(session.setStyleOverride(.painterly(.dots), for: id))
        XCTAssertEqual(recorder.seenStyles.last, .painterly(.dots))
        XCTAssertEqual(session.effectiveStyle(for: id), .painterly(.dots))
        // Persisted: a FRESH session over the same store sees the token (survives relaunch).
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(), defaults: defaults)
        try session2.load()
        XCTAssertEqual(session2.effectiveStyle(for: id), .painterly(.dots))
    }

    /// Clearing the override (nil) re-renders in the app default.
    func test_clearOverride_returnsToAppDefault() throws {
        let recorder = RecordingObscurer()
        let (session, _, id) = try makeSession(obscurer: recorder)
        _ = session.setStyleOverride(.sticker(.star), for: id)
        XCTAssertTrue(session.setStyleOverride(nil, for: id))
        XCTAssertEqual(recorder.seenStyles.last, .mosaic(.square))
        XCTAssertEqual(session.effectiveStyle(for: id), .mosaic(.square))
    }

    /// The session's face-fix re-obscures render in the photo's EFFECTIVE style, not the app default.
    func test_faceFixReObscure_usesEffectiveStyle() throws {
        let recorder = RecordingObscurer()
        let (session, _, id) = try makeSession(obscurer: recorder)
        _ = session.setStyleOverride(.mosaic(.crystal), for: id)
        let face = session.visibleFrames.first!.faces.first!
        _ = session.setDetectedFaceHidden(false, faceRect: face.rect, on: id)
        XCTAssertEqual(recorder.seenStyles.last, .mosaic(.crystal))
    }

    /// An unknown frame id is a clean no-op.
    func test_unknownFrame_isNoop() throws {
        let (session, _, _) = try makeSession(obscurer: RecordingObscurer())
        XCTAssertFalse(session.setStyleOverride(.mosaic(.hex), for: UUID()))
    }
}
```

NOTE: check `EncryptedPocketStore`'s actual initializer in `ios/MyClick/Store/Pocket/EncryptedPocketStore.swift` (it may take a directory + key or a convenience) and `FaceRecord`'s memberwise shape in `PocketJournal.swift`, and adjust `makeSession` to match — the existing `LightTableSessionTests.swift` has a working construction to copy. Do NOT weaken the assertions.

- [ ] **Step 2: Run to verify failure**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/LightTableSessionStyleTests 2>&1 | tail -5
```

Expected: **build FAILURE** — no member `effectiveStyle` / `setStyleOverride`.

- [ ] **Step 3: Implement on `LightTableSession`**

(a) Add the published map after `@Published var showMarkers` (line ~73):

```swift
    /// PER-PHOTO obscure style (spec section 5 layer 4 — the Light Table override). Seeded from each
    /// frame's persisted sidecar token on `load()`, written by the style rack via `setStyleOverride`.
    /// A photo listed here is PINNED to that style (its render was produced in it); a photo absent
    /// here renders in the stored app default. Pre-develop only by construction: develop removes the
    /// frame from the table, and the persisted render IS what develops — nothing re-renders after.
    @Published private(set) var styleOverrides: [UUID: ObscureStyle] = [:]
```

(b) In `load()` (line ~161), after `frames = try store.loadAll()...` add:

```swift
        // Seed the per-photo style map from the persisted sidecar tokens, so an override (and the
        // exact style every existing render is in) survives a relaunch. Legacy/nil tokens stay out
        // of the map and read as the app default.
        styleOverrides = Dictionary(uniqueKeysWithValues: frames.compactMap { frame in
            frame.styleToken.flatMap(ObscureStyle.init(token:)).map { (frame.id, $0) }
        })
```

(c) Add the API after `applyFaceFix` (line ~354):

```swift
    // MARK: - Per-photo obscure style (Obscure Styles v2, spec section 5 layer 4)

    /// The style THIS photo renders in: its pinned per-photo style if set, else the app default.
    func effectiveStyle(for id: UUID) -> ObscureStyle {
        styleOverrides[id] ?? AppSettings.storedObscureStyle(defaults: settingsDefaults)
    }

    /// Set (or clear, with nil) the per-photo style: decrypt the original, re-obscure the SAME
    /// hidden-face set in the new style, persist render + token, and pin the map. Lossless up to the
    /// leak boundary: the encrypted original is untouched, so styles flip freely pre-develop.
    /// FAIL-CLOSED end to end: any failure changes + persists NOTHING (the previous render stands)
    /// and surfaces `lastError`. Returns true on a successful persist.
    @discardableResult
    func setStyleOverride(_ style: ObscureStyle?, for id: UUID) -> Bool {
        guard frames.contains(where: { $0.id == id }) else { return false }
        let effective = style ?? AppSettings.storedObscureStyle(defaults: settingsDefaults)
        let original: CGImage
        do {
            original = try store.decryptOriginal(id)
        } catch {
            lastError = "Couldn't restyle that photo. Nothing was changed."
            print("[LightTable] style: could not decrypt original for \(id): \(error). No restyle.")
            return false
        }
        let faces = (frames.first(where: { $0.id == id })?.faces ?? []).map(FaceBridge.face)
        let hiddenRects = faces.filter { $0.isHidden }.map(\.rect)
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: effective, quality: .develop) else {
            lastError = "Couldn't restyle that photo. Nothing was changed."
            print("[LightTable] style: re-obscure failed for \(id). No restyle (fail-closed).")
            return false
        }
        do {
            try applyFaceFix(id: id, render: render, faces: faces, styleToken: effective.token)
            if let style {
                styleOverrides[id] = style
            } else {
                styleOverrides[id] = nil
            }
            return true
        } catch {
            lastError = "Couldn't save that style. Nothing was changed."
            print("[LightTable] style: persist failed for \(id): \(error). No restyle persisted.")
            return false
        }
    }
```

(d) Extend `applyFaceFix` (line ~344) to carry the token:

```swift
    func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace], styleToken: String? = nil) throws {
        let records = faces.map(FaceBridge.record)
        try store.update(id, render: render, faces: records,
                         styleToken: styleToken ?? effectiveStyle(for: id).token)
        ...
```

(rest of the body unchanged — the frame-patching block stays as is).

(e) Make the session's three re-obscure sites style-aware — in `placeManualMask` (line ~397), `setDetectedFaceHidden` (line ~508), and `identifyDetectedFace` (line ~573), change each

```swift
        guard let render = obscurer.obscure(original, blurring: hiddenRects) else {
```

to

```swift
        guard let render = obscurer.obscure(original, blurring: hiddenRects,
                                            style: effectiveStyle(for: id), quality: .develop) else {
```

- [ ] **Step 4: Run to verify it passes**

Same command as Step 2, plus the pre-existing session suite:

```bash
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/LightTableSessionStyleTests \
  -only-testing:MyClickTests/LightTableSessionTests 2>&1 | tail -6
```

Expected: **TEST SUCCEEDED.**

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableSession.swift \
        ios/MyClickTests/LightTable/LightTableSessionStyleTests.swift
git commit -m "feat(styles): per-photo style on the Light Table session — pinned map, effectiveStyle, fail-closed restyle"
```

---

### Task 11: Style-aware loupe (`LightTableInspectEditor`)

**Files:**
- Modify: `ios/MyClick/Review/LightTable/LightTableInspectEditor.swift` (`@State` block ~line 208, `refreshDisplay` ~line 1957, `persistIfChanged` ~line 1989)

**Interfaces:**
- Consumes: `session.effectiveStyle(for:)`, `session.styleOverrides` (Task 10).
- Produces: nothing new — the loupe's live re-render and its close-time persist now honour the photo's effective style and refresh when the rack changes it.

- [ ] **Step 1: Implement**

(a) Add a style change-key beside `@State private var displayBlurKey: [CGRect] = []` (line ~208):

```swift
    /// The style token the cached `display` was rendered in — part of the change key, so a rack
    /// restyle while the loupe is open rebuilds the render (blur set alone no longer suffices).
    @State private var displayStyleToken: String = ""
```

(b) `refreshDisplay` (line ~1957) becomes:

```swift
    private func refreshDisplay() {
        guard let original else { return }
        let rects = blurRects
        let styleToken = session.effectiveStyle(for: frame.id).token
        guard rects != displayBlurKey || styleToken != displayStyleToken || display == nil else { return }
        #if DEBUG
        ObscureInvocationCounter.record()
        #endif
        if let out = obscurer.obscure(original, blurring: rects,
                                      style: session.effectiveStyle(for: frame.id), quality: .develop) {
            display = out
            displayBlurKey = rects
            displayStyleToken = styleToken
        } else {
            print("[LightTable] inspect: re-obscure failed for \(frame.id) — keeping the previous render.")
        }
    }
```

(c) `persistIfChanged` (line ~1992): change the final re-obscure to

```swift
        guard let finalRender = obscurer.obscure(original, blurring: blurRects,
                                                 style: session.effectiveStyle(for: target.id),
                                                 quality: .develop) else {
```

(d) Refresh on rack changes: on the editor's OUTERMOST view in `body` (the same root container that carries the editor's existing top-level modifiers), add:

```swift
        .onChange(of: session.styleOverrides) { _ in refreshDisplay() }
```

(`session` is an `@ObservedObject` on this view — line 53 — and `styleOverrides` is `Equatable`, so this compiles and fires on every rack selection.)

- [ ] **Step 2: Build + run the loupe-adjacent suites**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/InspectHandleDragRigTests \
  -only-testing:MyClickTests/LightTableSessionTests 2>&1 | tail -5
```

Expected: **TEST SUCCEEDED.**

- [ ] **Step 3: Commit**

```bash
git add ios/MyClick/Review/LightTable/LightTableInspectEditor.swift
git commit -m "feat(styles): loupe renders + persists in the photo's effective style, refreshing on rack changes"
```

---

### Task 12: The Styles rack at the Light Table

**Files:**
- Modify: `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift` (`ToggleSpec` — add `accentWhenOn` + the `styles` catalogue entry, ~lines 293-351)
- Modify: `ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift` (`BarToggle`, lines ~900-928)
- Create: `ios/MyClick/Review/LightTable/Pill/StyleRackView.swift`
- Modify: `ios/MyClick/Review/LightTable/LightTableView.swift` (state, `lightTableTools` ~line 2345, the pill mount ~lines 1448-1481)
- Test: extend `ios/MyClickTests/ObscureStyleTests.swift` (rack selection model)

**Interfaces:**
- Consumes: `session.effectiveStyle(for:)`, `session.setStyleOverride(_:for:)`, `session.styleOverrides` (Task 10).
- Produces: `ToggleSpec.styles`; `ToggleSpec.accentWhenOn: Bool`; `StyleRackView(selected:isOverridden:onSelect:onClear:)`; `StyleRackSelection.isSelected(chip:selected:)` (pure, tested).

- [ ] **Step 1: Write the failing test (the pure selection model)**

Append to `ios/MyClickTests/ObscureStyleTests.swift`:

```swift
    /// The rack's chip-selection rule: a family chip is "selected" when the effective style is any
    /// member of its family (the variant strip refines it), so Mosaic lights up for hex and crystal.
    func test_rackSelection_familyChips() {
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .mosaic(.hex)))
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .sticker(.smiley), selected: .sticker(.heart)))
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .painterly(.watercolor), selected: .painterly(.watercolor)))
        XCTAssertFalse(StyleRackSelection.isSelected(chip: .painterly(.watercolor), selected: .painterly(.dots)))
        XCTAssertFalse(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .sticker(.star)))
    }
```

Run (expect **build FAILURE**, `cannot find 'StyleRackSelection'`):

```bash
cd ios && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ObscureStyleTests 2>&1 | tail -5
```

- [ ] **Step 2: `ToggleSpec` — accent flag + the styles entry**

In `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift`, inside `struct ToggleSpec` add after `var cardIcon: ToolIconKind? = nil`:

```swift
    /// PANEL-OPEN toggles (the Styles rack) mark their ON state with the blue action ACCENT instead
    /// of the monochrome white fill — per the Obscure Styles spec ("icon-only, blue when active"):
    /// this chip's ON means "a panel is open", an action-mode, not a data state. Every ordinary
    /// toggle leaves this false and keeps the one monochrome rule.
    var accentWhenOn: Bool = false
```

and add the catalogue entry after `static let markers`:

```swift
    /// The Light Table STYLES rack toggle (Obscure Styles v2). ON = the style rack is open, grown
    /// from the pill; the rack restyles the CURRENT photo's strangers live, pre-develop.
    static let styles = ToggleSpec(
        id: "styles",
        name: "Styles",
        onGlyph: "paintpalette.fill",
        offGlyph: "paintpalette",
        onMeaning: "Pick how strangers look in this photo",
        offMeaning: "Styles closed",
        accentWhenOn: true)
```

(NOTE: `accentWhenOn` is declared after `cardIcon`, so the memberwise init keeps its parameter order — the entry above passes it by label, omitting `cardIcon`.)

- [ ] **Step 3: `BarToggle` accent branch**

In `ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift`, replace `BarToggle`'s `body` (lines ~905-927) with:

```swift
    var body: some View {
        let on = tool.isOn()
        let accent = tool.spec?.accentWhenOn == true
        return Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(on ? (accent ? Color.accentColor : Color.white) : Color.white.opacity(0.12))
                    .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
                if let icon = tool.cardIcon {
                    ToolIconView(kind: icon, on: on, tint: on ? (accent ? .white : .black) : .white,
                                 size: size * 0.82)
                } else {
                    Image(systemName: tool.glyph)
                        .font(.system(size: size * 0.52, weight: .semibold))
                        .foregroundStyle(on ? (accent ? Color.white : Color.black) : Color.white)
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.toggle.\(tool.id)")
        .accessibilityLabel("\(tool.label), \(on ? "on" : "off")")
    }
```

- [ ] **Step 4: `StyleRackView`**

Create `ios/MyClick/Review/LightTable/Pill/StyleRackView.swift`:

```swift
import SwiftUI

/// The pure family-chip selection rule the rack and its test share: a chip is lit when the effective
/// style is ANY member of its family (variant/glyph strips refine within the family).
enum StyleRackSelection {
    static func isSelected(chip: ObscureStyle, selected: ObscureStyle) -> Bool {
        switch (chip, selected) {
        case (.mosaic, .mosaic), (.sticker, .sticker): return true
        case (.painterly(let a), .painterly(let b)):   return a == b
        default:                                       return false
        }
    }
}

/// THE STYLE RACK (Obscure Styles v2, spec section 5 layer 4) — grown from the floating tool pill's
/// Styles toggle, following the pill's card expansion pattern (same spring, bottom-anchored). One row
/// of family chips (Mosaic / Watercolor / Dots / Sticker), plus a variant sub-strip when Mosaic is
/// selected and a glyph sub-strip when Sticker is. Selection restyles the CURRENT photo's strangers
/// live, pre-develop (the host wires `onSelect` to `session.setStyleOverride`). Monochrome chrome;
/// the blue accent marks the selected chip (selection is an action state). No blank forms, no popups.
struct StyleRackView: View {
    /// The current photo's EFFECTIVE style (override or app default) — drives the lit chips.
    let selected: ObscureStyle
    /// Whether the photo carries its own override (shows the "App default" reset chip).
    let isOverridden: Bool
    let onSelect: (ObscureStyle) -> Void
    let onClear: () -> Void

    /// One sub-strip entry (a struct, not a tuple — ForEach needs an Identifiable/keypath-able id).
    private struct SubItem: Identifiable {
        let label: String
        let style: ObscureStyle
        let on: Bool
        var id: String { style.token }
    }

    private var stickerGlyphForSelection: ObscureStyle.StickerGlyph {
        if case .sticker(let g) = selected { return g }
        return .smiley
    }

    private var mosaicVariantForSelection: ObscureStyle.MosaicVariant {
        if case .mosaic(let v) = selected { return v }
        return .square
    }

    var body: some View {
        VStack(spacing: 8) {
            // Variant / glyph SUB-STRIP (above the family row, nearest the photo).
            if case .mosaic = selected {
                subStrip(items: ObscureStyle.MosaicVariant.allCases.map {
                    SubItem(label: $0.rawValue.capitalized, style: .mosaic($0),
                            on: mosaicVariantForSelection == $0)
                })
            }
            if case .sticker = selected {
                subStrip(items: ObscureStyle.StickerGlyph.allCases.map {
                    SubItem(label: $0.rawValue.capitalized, style: .sticker($0),
                            on: stickerGlyphForSelection == $0)
                })
            }
            // FAMILY ROW.
            HStack(spacing: 8) {
                familyChip("Mosaic", .mosaic(mosaicVariantForSelection))
                familyChip("Watercolor", .painterly(.watercolor))
                familyChip("Dots", .painterly(.dots))
                familyChip("Sticker", .sticker(stickerGlyphForSelection))
                if isOverridden {
                    Button(action: onClear) {
                        Text("App default")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("styleRack.clear")
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.62)))
    }

    private func familyChip(_ label: String, _ style: ObscureStyle) -> some View {
        let on = StyleRackSelection.isSelected(chip: style, selected: selected)
        return Button { onSelect(style) } label: {
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(on ? Color.white : Color.white.opacity(0.85))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(on ? Color.accentColor : Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("styleRack.\(style.token)")
    }

    private func subStrip(items: [SubItem]) -> some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                Button { onSelect(item.style) } label: {
                    Text(item.label)
                        .font(.caption)
                        .foregroundStyle(item.on ? Color.white : Color.white.opacity(0.8))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(item.on ? Color.accentColor : Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("styleRack.variant.\(item.style.token)")
            }
        }
    }
}
```

- [ ] **Step 5: Mount in `LightTableView`**

In `ios/MyClick/Review/LightTable/LightTableView.swift`:

(a) Add state near the other view `@State`s (beside `@State private var inspecting: LightTableFrame?`, line ~197):

```swift
    /// Whether the STYLE RACK (Obscure Styles v2) is open — flipped by the pill's Styles toggle.
    @State private var stylesRackOpen = false
```

(b) Add the target-photo resolver as a private computed property near `currentPillSurface` (line ~2257):

```swift
    /// The photo the style rack edits: the inspected frame in the loupe, else the centred negative on
    /// the strip. nil on an empty table (the rack then renders nothing).
    private var styleTargetFrameID: UUID? {
        if let inspecting { return inspecting.id }
        let negatives = session.negativeFrames
        guard negatives.indices.contains(session.currentIndex) else { return negatives.first?.id }
        return negatives[session.currentIndex].id
    }
```

(c) In `lightTableTools(for:)` (line ~2345), add the toggle to the returned array directly after the `.markers` entry:

```swift
                // STYLES (Obscure Styles v2) — opens the style rack grown from the pill. Icon-only on
                // the bar, blue when the rack is open (accentWhenOn: a panel-open state, not data).
                // Restyles the CURRENT photo's strangers live; develop stays the unchanged lock.
                PillTool.toggle(spec: .styles,
                                isOn: { stylesRackOpen },
                                activate: { stylesRackOpen.toggle() }),
```

(d) Mount the rack: on the SAME container that hosts the `FloatingToolPill` mount (the view carrying `.id(currentPillSurface)`, lines ~1448-1481 — attach to that container's PARENT so the rack overlays the whole surface), add:

```swift
        .overlay(alignment: .bottom) {
            if stylesRackOpen, let targetID = styleTargetFrameID {
                StyleRackView(
                    selected: session.effectiveStyle(for: targetID),
                    isOverridden: session.styleOverrides[targetID] != nil,
                    onSelect: { style in _ = session.setStyleOverride(style, for: targetID) },
                    onClear: { _ = session.setStyleOverride(nil, for: targetID) }
                )
                .padding(.bottom, 96)   // clear of the drying-line band; tune on device
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: stylesRackOpen)
```

(The spring constants match the pill's own card expansion — `FloatingToolPill.swift` line ~375.)

- [ ] **Step 6: Run the tests + build**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/ObscureStyleTests 2>&1 | tail -5
```

Expected: **TEST SUCCEEDED** (8 tests including the rack-selection rule), and the app target builds.

- [ ] **Step 7: Commit**

```bash
git add ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift \
        ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift \
        ios/MyClick/Review/LightTable/Pill/StyleRackView.swift \
        ios/MyClick/Review/LightTable/LightTableView.swift \
        ios/MyClickTests/ObscureStyleTests.swift
git commit -m "feat(styles): Light Table style rack grown from the pill — family chips + variant/glyph strips, live restyle"
```

---

### Task 13: Settings picker with live-rendered swatches

**Files:**
- Create: `ios/MyClick/Settings/ObscureStyleSection.swift`
- Modify: `ios/MyClick/Settings/SettingsView.swift` (mount after the Enrolment section, ~line 135)
- Test: `ios/MyClickTests/SyntheticFaceTests.swift`

**Interfaces:**
- Consumes: `AppSettings.obscureStyle` (Task 2), `EllipseObscurer.obscure(_:blurring:style:quality:)` (Task 7).
- Produces: `SyntheticFace.image(side:)` (deterministic, no real person); `ObscureStyleSection(settings:)`.

- [ ] **Step 1: Write the failing test**

Create `ios/MyClickTests/SyntheticFaceTests.swift`:

```swift
import XCTest
import CoreGraphics
@testable import MyClick

final class SyntheticFaceTests: XCTestCase {
    /// The swatch sample face is generated, deterministic, and sized as asked — never a real person.
    func test_syntheticFace_deterministic() {
        let a = SyntheticFace.image(side: 96)
        let b = SyntheticFace.image(side: 96)
        XCTAssertEqual(a.width, 96)
        XCTAssertEqual(a.height, 96)
        func bytes(_ img: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: 96 * 96 * 4)
            let ctx = CGContext(data: &px, width: 96, height: 96, bitsPerComponent: 8,
                                bytesPerRow: 96 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 96, height: 96))
            return px
        }
        XCTAssertEqual(bytes(a), bytes(b))
    }

    /// Two different styles applied to the sample face render two different swatches (the picker's
    /// whole point: the swatch shows the actual look).
    func test_styleSwatches_differPerStyle() throws {
        let mosaic = try XCTUnwrap(SyntheticFace.swatch(style: .mosaic(.square), side: 96))
        let watercolor = try XCTUnwrap(SyntheticFace.swatch(style: .painterly(.watercolor), side: 96))
        func bytes(_ img: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
            let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8,
                                bytesPerRow: img.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return px
        }
        XCTAssertNotEqual(bytes(mosaic), bytes(watercolor))
    }
}
```

- [ ] **Step 2: Run to verify failure**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/SyntheticFaceTests 2>&1 | tail -5
```

Expected: **build FAILURE** — `cannot find 'SyntheticFace' in scope`.

- [ ] **Step 3: Implement**

Create `ios/MyClick/Settings/ObscureStyleSection.swift`:

```swift
import SwiftUI
import CoreGraphics

/// A GENERATED face-like sample graphic for the style swatches — deliberately synthetic: no real
/// person's photo ever ships in the bundle. Simple CoreGraphics shapes (face disc, hair, eyes,
/// mouth) on a muted backdrop; deterministic so swatch renders are cacheable and testable.
enum SyntheticFace {
    /// The face box within a `side` x `side` sample (top-left origin) — what the swatch obscures.
    static func faceBox(side: CGFloat) -> CGRect {
        CGRect(x: side * 0.25, y: side * 0.22, width: side * 0.5, height: side * 0.56)
    }

    static func image(side: Int) -> CGImage {
        let s = CGFloat(side)
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Backdrop (muted slate).
        ctx.setFillColor(CGColor(red: 0.28, green: 0.32, blue: 0.38, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        // CG context is bottom-left origin; the face is drawn centred so the flip is immaterial.
        // Shoulders.
        ctx.setFillColor(CGColor(red: 0.45, green: 0.52, blue: 0.60, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.15, y: -s * 0.15, width: s * 0.7, height: s * 0.4))
        // Head.
        ctx.setFillColor(CGColor(red: 0.87, green: 0.72, blue: 0.60, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.28, y: s * 0.25, width: s * 0.44, height: s * 0.5))
        // Hair cap.
        ctx.setFillColor(CGColor(red: 0.32, green: 0.24, blue: 0.18, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.27, y: s * 0.52, width: s * 0.46, height: s * 0.26))
        // Eyes.
        ctx.setFillColor(CGColor(red: 0.15, green: 0.13, blue: 0.12, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.37, y: s * 0.48, width: s * 0.06, height: s * 0.07))
        ctx.fillEllipse(in: CGRect(x: s * 0.57, y: s * 0.48, width: s * 0.06, height: s * 0.07))
        // Mouth.
        ctx.setStrokeColor(CGColor(red: 0.55, green: 0.30, blue: 0.28, alpha: 1))
        ctx.setLineWidth(max(1, s * 0.02))
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: s * 0.42, y: s * 0.36))
        ctx.addQuadCurve(to: CGPoint(x: s * 0.58, y: s * 0.36),
                         control: CGPoint(x: s * 0.5, y: s * 0.32))
        ctx.strokePath()
        return ctx.makeImage()!
    }

    /// One swatch: the sample face with `style` applied through the REAL render path (the ellipse
    /// obscurer at develop quality — the same fill the photo pipeline uses), so the swatch IS the
    /// look, never an approximation. Nil only if the render path fails.
    static func swatch(style: ObscureStyle, side: Int) -> CGImage? {
        EllipseObscurer().obscure(image(side: side), blurring: [faceBox(side: CGFloat(side))],
                                  style: style, quality: .develop)
    }
}

/// The Settings "Strangers" section (Obscure Styles v2, spec section 5 layer 2): the app-default
/// style picked from LIVE-RENDERED visual swatches — each swatch is the style applied to the
/// synthetic sample face through the real render path. Never a blank form, never a dropdown of
/// words. Inline selection persists immediately (no Save). Monochrome chrome; the blue accent ring
/// marks the selection (an action state).
struct ObscureStyleSection: View {
    @ObservedObject var settings: AppSettings
    /// Rendered once per appearance; keyed by token. Rendering happens off-main in `.task`.
    @State private var swatches: [String: CGImage] = [:]

    private static let swatchSide = 88

    private var currentGlyph: ObscureStyle.StickerGlyph {
        if case .sticker(let g) = settings.obscureStyle { return g }
        return .smiley
    }

    /// The picker row: the flat selectable looks, with Sticker shown in the CURRENT glyph.
    private var pickerStyles: [ObscureStyle] {
        ObscureStyle.allSelectable.map {
            if case .sticker = $0 { return .sticker(currentGlyph) }
            return $0
        }
    }

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(pickerStyles, id: \.token) { style in
                        swatchCell(style)
                    }
                }
                .padding(.vertical, 4)
            }
            if case .sticker = settings.obscureStyle {
                HStack(spacing: 10) {
                    ForEach(ObscureStyle.StickerGlyph.allCases, id: \.rawValue) { glyph in
                        glyphCell(glyph)
                    }
                }
            }
        } header: {
            Text("Strangers")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("How people outside your Clicks look in every photo you take or import. Pick a look here as your default; you can restyle any single photo on the Light Table before it develops. Photos already developed keep the look they were developed with.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
        .task { await renderSwatches() }
        .onChange(of: settings.obscureStyle) { _ in Task { await renderSwatches() } }
    }

    private func swatchCell(_ style: ObscureStyle) -> some View {
        let selected = isSelected(style)
        return Button {
            settings.obscureStyle = style
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let cg = swatches[style.token] {
                        Image(decorative: cg, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.white.opacity(0.08)   // brief placeholder while the swatch renders
                    }
                }
                .frame(width: CGFloat(Self.swatchSide), height: CGFloat(Self.swatchSide))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(selected ? Color.accentColor : Color.white.opacity(0.2),
                                lineWidth: selected ? 3 : 1)
                )
                Text(style.displayName)
                    .font(.caption)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("styleSwatch.\(style.token)")
        .accessibilityLabel("\(style.displayName)\(selected ? ", selected" : "")")
    }

    private func glyphCell(_ glyph: ObscureStyle.StickerGlyph) -> some View {
        let selected = currentGlyph == glyph
        return Button {
            settings.obscureStyle = .sticker(glyph)
        } label: {
            Group {
                if let ui = UIImage(named: StickerGlyphLoader.assetName(for: glyph)) {
                    Image(uiImage: ui).resizable().scaledToFit().padding(6)
                } else {
                    Text(glyph.rawValue.capitalized).font(.caption2)
                }
            }
            .frame(width: 44, height: 44)
            .background(
                Circle().fill(Color.white.opacity(0.08))
                    .overlay(Circle().stroke(selected ? Color.accentColor : Color.white.opacity(0.2),
                                             lineWidth: selected ? 3 : 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("styleGlyph.\(glyph.rawValue)")
    }

    private func isSelected(_ style: ObscureStyle) -> Bool {
        if case .sticker = style, case .sticker = settings.obscureStyle { return true }
        return settings.obscureStyle == style
    }

    /// Render every swatch off the main actor (each is a real CoreImage obscure pass).
    private func renderSwatches() async {
        let styles = pickerStyles
        let side = Self.swatchSide
        let rendered: [String: CGImage] = await Task.detached(priority: .userInitiated) {
            var out: [String: CGImage] = [:]
            for style in styles {
                if let cg = SyntheticFace.swatch(style: style, side: side) { out[style.token] = cg }
            }
            return out
        }.value
        swatches = rendered
    }
}
```

Mount it in `ios/MyClick/Settings/SettingsView.swift`: directly after the Enrolment section's closing `.cardSurface()` (line ~135), add:

```swift
            // Stranger style (Obscure Styles v2) — the app default, picked from live-rendered
            // swatches on a synthetic sample face (never a real person). Ships in every build.
            ObscureStyleSection(settings: settings)
```

- [ ] **Step 4: Run the tests + build**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MyClickTests/SyntheticFaceTests 2>&1 | tail -5
```

Expected: **TEST SUCCEEDED**, 2/2, and the app target builds.

- [ ] **Step 5: Commit**

```bash
git add ios/MyClick/Settings/ObscureStyleSection.swift ios/MyClick/Settings/SettingsView.swift \
        ios/MyClickTests/SyntheticFaceTests.swift
git commit -m "feat(styles): Settings app-default picker with live-rendered swatches on a synthetic sample face"
```

---

### Task 14: Full test sweep + docs ripple (ADR-0014 vocabulary note)

**Files:**
- Modify (docs repo, `main`): `docs/adr/0014-unified-photo-provenance.md` — append the style-vocabulary amendment
- Docs commit goes DIRECT TO MAIN via an ephemeral worktree (repo rule: documents live on main; never commit docs to the code branch)

- [ ] **Step 1: Full unit sweep on the code branch**

```bash
cd ios && xcodegen generate && xcodebuild test -project MyClick.xcodeproj -scheme MyClick \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' 2>&1 | tail -10
```

Expected: **TEST SUCCEEDED** (the default `MyClick.xctestplan` — hardware-dependent tests are excluded by the plan). Fix any stragglers before proceeding.

- [ ] **Step 2: ADR-0014 amendment (docs, direct to main)**

In an ephemeral worktree off `origin/main` (`git -C <repo-root> worktree add --detach /tmp/wt-adr14 origin/main`), append to `docs/adr/0014-unified-photo-provenance.md` (end of file):

```markdown
## Amendment — obscure-style vocabulary (2026-07-07, Obscure Styles v2 Phase 1)

The stamp gains an identity-free `style` field: the obscure-style vocabulary token the render was
developed in. Values: `mosaic.square` | `mosaic.hex` | `mosaic.crystal` | `painterly.watercolor` |
`painterly.dots` | `sticker.smiley` | `sticker.star` | `sticker.heart`, plus the legacy value
`gaussian` for photos developed before styles existed (a stamp with no `style` key decodes as
`gaussian`; new develops never write it). Adding the field does not bump the schema version — the
codec is forward/backward tolerant per the original design. The on-device report resolves tokens to
display names locally (`Blur (legacy)` for `gaussian`); unknown future tokens surface as-is,
gracefully, never as "tampered". Per-destination copies (each outgoing copy's stamp recording the
style it was actually rendered in) land with destination lenses in Phase 2.
```

Commit + push:

```bash
git -C /tmp/wt-adr14 add docs/adr/0014-unified-photo-provenance.md
git -C /tmp/wt-adr14 commit -m "docs(adr): ADR-0014 amendment — obscure-style provenance vocabulary (Phase 1)"
git -C /tmp/wt-adr14 push origin HEAD:main
git -C <repo-root> worktree remove --force /tmp/wt-adr14
```

- [ ] **Step 3: Confirm the PROTOCOL.md gate**

Before any merge to staging: confirm with Carl that the separate agent's PROTOCOL.md update (the section-8 anonymity-gate floors as normative text in the myclick-protocol repo) has landed. **Do not merge without it** — protocol spec first, code second.

- [ ] **Step 4: Push the branch + device-test handoff**

```bash
git push origin HEAD
```

Then report to Carl with a numbered device test list scoped to this change (do NOT install to his iPhone without explicit permission):

1. Viewfinder with a stranger in frame — the live preview obscures with a square mosaic (not the old smudge).
2. Settings > Strangers — six swatches render the sample face in each look; tapping one selects it (blue ring); pick Sticker and the glyph row appears.
3. Capture a photo of a stranger — the Light Table render is in the app-default style.
4. Light Table > pill > Styles (palette chip, turns blue) — the rack grows from the bottom; tap Watercolor — the photo's strangers restyle live; variants strip appears for Mosaic; glyph strip for Sticker.
5. Kill + relaunch — the restyled photo still shows its per-photo style; "App default" chip resets it.
6. Develop the photo — the Photos copy carries the style; Settings > provenance report shows the style name; an OLD (pre-build) developed photo reports "Blur (legacy)".
7. Mode B import a small batch — imported photos render in the app default.

---

## Self-review record

- **Spec coverage (Phase 1 scope):** model + vocabulary (Task 1), app default + factory default (Tasks 2, 13), mosaic three variants with fixed-block-count gate (Task 3), painterly two variants with radius floors + no-warping-by-construction (Task 4), sticker glyph-over-guarantee-blur with glyph selection (Tasks 5, 6, 12, 13), pipeline fill swap with unchanged mask machinery (Task 7), provenance vocabulary incl. legacy gaussian (Task 8), capture/live/Mode B effective style + live-budget decision (Task 9), Light Table per-photo override, live pre-develop restyle, develop locks by construction (Tasks 10-12), Gaussian retirement (no case, unselectable, legacy display only — Tasks 1, 7), spec ripple ADR-0014 + PROTOCOL.md gate (Task 14). Destination lenses / DoF / removal / per-Click styles / Mode B house style: explicitly out of scope (header).
- **Placeholder scan:** no TBDs; every code step carries full code. Two deliberate look-and-adjust notes (Task 10 store/FaceRecord construction — copy from the existing working test; Task 11/12 attachment points given by line anchor) are bounded to locating an anchor, never to inventing behaviour.
- **Type consistency:** `obscure(_:blurring:style:quality:)` is uniform across Tasks 7-13; tokens are `String` everywhere (`styleToken`), styles are `ObscureStyle`; `StyleFill.Quality` spelled identically in the protocol, FrameProcessor, and tests; `appendPersisted`/`putUndecided`/`update` parameter names match their call sites.
