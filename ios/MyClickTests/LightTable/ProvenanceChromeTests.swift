import XCTest
import CoreGraphics
@testable import MyClick

/// Pins the X2 provenance redesign: As Taken–style pill content (not an on-photo watermark), gated by the
/// shared presentation seam, and rebound to the current photo.
@MainActor
final class ProvenanceChromeTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("prov-pill-\(UUID().uuidString)")
        suiteName = "prov-pill-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        return ctx.makeImage()!
    }

    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    func test_pillContent_listsStampSafeFieldsOnly() {
        let capture = UUID()
        let frame = LightTableFrame(
            id: UUID(), thumbnail: img(), contributingClickIDs: [capture],
            mode: "c", styleToken: "mosaic.hex",
            faces: [
                FaceRecord(rect: .zero, isMatch: true, isHidden: false, source: "detected", shape: "rect",
                           name: "Must not appear", personID: UUID()),
                FaceRecord(rect: .zero, isMatch: false, isHidden: true, source: "detected", shape: "rect"),
            ],
            createdAt: Date(timeIntervalSince1970: 0))
        let summary = ProvenanceOverlaySummary(frame: frame, clickName: { $0 == capture ? "Greenfield 3B" : nil })
        let content = ProvenancePillContent(summary: summary)

        XCTAssertEqual(content.lines[0], "Capture · Mosaic (hex)")
        XCTAssertEqual(content.lines[1], "Kept 1  Obscured 1  Removed 0")
        XCTAssertEqual(content.lines[2], "Greenfield 3B")
        XCTAssertFalse(content.accessibilityLabel.contains("Must not appear"))
        XCTAssertTrue(content.accessibilityLabel.hasPrefix(ProvenancePillContent.accessibilityPrefix))
    }

    func test_pillContent_omitsEmptyClickLine() {
        let frame = LightTableFrame(id: UUID(), thumbnail: img(), contributingClickIDs: [],
                                    mode: "i", styleToken: "sticker.heart", faces: [],
                                    createdAt: Date(timeIntervalSince1970: 0))
        let content = ProvenancePillContent(summary: ProvenanceOverlaySummary(frame: frame, clickName: { _ in nil }))

        XCTAssertEqual(content.lines[0], "Import · Sticker")
        XCTAssertEqual(content.lines[1], "Kept 0  Obscured 0  Removed 0")
        XCTAssertEqual(content.lines.count, 3, "timestamp only after counts when no Click names")
    }

    /// X57 — the LIVE Light Table summary prepends a "Taken by <account email>" accountability headline (verbatim
    /// email, matching the Stream 1-up pill's `ProvenanceInfoContent.takenByPrefix` treatment) when the signed-in
    /// email resolves; a nil email omits it (graceful absence, never a placeholder).
    func test_pillContent_prependsTakenByLine_whenPhotographerEmailPresent() {
        let frame = LightTableFrame(id: UUID(), thumbnail: img(), contributingClickIDs: [],
                                    mode: "c", styleToken: "mosaic.hex", faces: [],
                                    createdAt: Date(timeIntervalSince1970: 0))
        let withEmail = ProvenanceOverlaySummary(frame: frame, clickName: { _ in nil },
                                                 photographerEmail: "marketing@greenfield.edu")
        let content = ProvenancePillContent(summary: withEmail)
        XCTAssertEqual(content.lines[0], "Taken by marketing@greenfield.edu")
        XCTAssertEqual(content.lines[1], "Capture · Mosaic (hex)")
        XCTAssertTrue(content.accessibilityLabel.contains("Taken by marketing@greenfield.edu"))

        let bare = ProvenancePillContent(summary: ProvenanceOverlaySummary(frame: frame, clickName: { _ in nil }))
        XCTAssertFalse(bare.lines.contains { $0.hasPrefix(ProvenanceInfoContent.takenByPrefix) },
                       "no email → no headline (graceful absence)")
        XCTAssertEqual(bare.lines[0], "Capture · Mosaic (hex)")
    }

    func test_stripCentrePlate_mountsProvenanceIndependentlyOfBrush() {
        XCTAssertTrue(StripCentrePlateProvenance.mountsOverlay(isCentre: true, hasSummary: true))
        XCTAssertFalse(StripCentrePlateProvenance.mountsOverlay(isCentre: false, hasSummary: true))
        XCTAssertFalse(StripCentrePlateProvenance.mountsOverlay(isCentre: true, hasSummary: false))
    }

    // MARK: - X30 loupe safe-area clamping

    func test_loupeChrome_layout_insetsBySafeAreaOnFullBleedGlass() {
        // Full-bleed host (layout == screen): must clear Dynamic Island with safeTop + gap.
        let screen = CGSize(width: 402, height: 874)
        let chrome = ProvenanceLoupeChrome.layout(screen: screen, layout: screen, safeTop: 59)
        let expectedY = ProvenanceLoupeChrome.islandClearance(safeTop: 59, screenHeight: screen.height)
            + ProvenanceLoupeChrome.topGap
        XCTAssertEqual(chrome.origin.y, expectedY)
        XCTAssertEqual(chrome.origin.x, ProvenanceLoupeChrome.leadingInset)
        XCTAssertEqual(chrome.maxWidth,
                       402 - ProvenanceLoupeChrome.leadingInset - ProvenanceLoupeChrome.trailingInset)
        XCTAssertTrue(ProvenanceLoupeChrome.isFullyVisible(chrome, in: screen))
    }

    func test_loupeChrome_deviceCase_phantomWidthAndSafeReducedHeight_neverClips() {
        // THE 1602 DEVICE BUG. Body geo: phantom-inflated width + shorter-than-glass height, while the
        // surface top still aligns with glass top. Prior "topGap only when shorter" skipped safeTop →
        // pill under Island/Live Activity. Prior true-glass centre → negative Y. Naive x=12 → left clip.
        let screen = CGSize(width: 402, height: 874)
        let layout = CGSize(width: 583.5, height: 781) // shorter than glass (~874 − 59 − 34)
        let buggyY = ProvenanceLoupeChrome.buggyCenteredFrameMinY(screenHeight: screen.height,
                                                                  layoutHeight: layout.height)
        XCTAssertLessThan(buggyY, 0, "prior true-glass centre produced negative Y — the Island clip")
        XCTAssertTrue(ProvenanceLoupeChrome.layoutAlreadyBelowIsland(screenHeight: screen.height,
                                                                     layoutHeight: layout.height),
                      "height gap alone is NOT proof the top is below the Island")

        let chrome = ProvenanceLoupeChrome.layout(screen: screen, layout: layout, safeTop: 59)
        let overhang = ProvenanceLoupeChrome.glassMinX(screenWidth: screen.width, layoutWidth: layout.width)
        let expectedY = ProvenanceLoupeChrome.islandClearance(safeTop: 59, screenHeight: screen.height)
            + ProvenanceLoupeChrome.topGap
        XCTAssertEqual(overhang, (583.5 - 402) / 2, accuracy: 0.01)
        XCTAssertEqual(chrome.origin.x, overhang + ProvenanceLoupeChrome.leadingInset, accuracy: 0.01,
                       "pill leading must clear phantom overhang (not sit at x=12)")
        XCTAssertEqual(chrome.origin.y, expectedY, accuracy: 0.01,
                       "shorter layout must STILL apply safeTop — topGap alone leaves pill under Island")
        XCTAssertGreaterThan(chrome.origin.y, ProvenanceLoupeChrome.topGap,
                             "must not regress to the 1602 topGap-only shortcut")
        XCTAssertGreaterThan(chrome.origin.x, ProvenanceLoupeChrome.leadingInset,
                             "must shift past overhang; bare leadingInset alone would still clip")
        XCTAssertTrue(ProvenanceLoupeChrome.isFullyVisible(chrome, in: layout))
        XCTAssertLessThan(chrome.origin.x + chrome.maxWidth, layout.width)
        // Pill band stays inside the centred true-glass strip.
        XCTAssertLessThanOrEqual(chrome.origin.x + chrome.maxWidth,
                                 overhang + screen.width - ProvenanceLoupeChrome.trailingInset + 0.5)
    }

    func test_loupeChrome_layout_respectsHorizontalSafeInsets() {
        let screen = CGSize(width: 402, height: 874)
        let chrome = ProvenanceLoupeChrome.layout(screen: screen, layout: screen, safeTop: 50,
                                                  safeLeading: 8, safeTrailing: 16)
        XCTAssertEqual(chrome.origin.x, 8 + ProvenanceLoupeChrome.leadingInset)
        XCTAssertEqual(chrome.maxWidth,
                       402 - chrome.origin.x - 16 - ProvenanceLoupeChrome.trailingInset)
    }

    func test_loupeChrome_pillOrigin_staysOnScreenInsidePhantomGeo() {
        let screen = CGSize(width: 402, height: 874)
        let phantom = CGSize(width: 583.5, height: 892)
        let naiveX: CGFloat = 12
        XCTAssertLessThan(naiveX, ProvenanceLoupeChrome.glassMinX(screenWidth: screen.width,
                                                                  layoutWidth: phantom.width),
                          "naive leading inset sits in the off-screen phantom overhang")

        let origin = ProvenanceLoupeChrome.pillContentOrigin(
            screen: screen, layout: phantom, safeTop: 59)
        XCTAssertGreaterThanOrEqual(origin.x, 0, "pill leading edge must clear the left glass edge")
        XCTAssertGreaterThanOrEqual(origin.y, 0, "pill top must never go negative (Island clip)")
        let expectedY = ProvenanceLoupeChrome.islandClearance(safeTop: 59, screenHeight: screen.height)
            + ProvenanceLoupeChrome.topGap
        XCTAssertEqual(origin.y, expectedY, accuracy: 0.01)
        let chrome = ProvenanceLoupeChrome.layout(screen: screen, layout: phantom, safeTop: 59)
        XCTAssertTrue(ProvenanceLoupeChrome.isFullyVisible(chrome, in: phantom))
        let frame = ProvenanceLoupeChrome.trueGlassOrigin(screen: screen, layout: phantom)
        XCTAssertEqual(frame.x, (phantom.width - screen.width) / 2, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(frame.y, 0, "trueGlassOrigin Y must clamp — never negative")
    }

    func test_loupeChrome_pillOrigin_agreesWhenGeoIsAlreadyTrueGlass() {
        let glass = CGSize(width: 402, height: 874)
        let origin = ProvenanceLoupeChrome.pillContentOrigin(
            screen: glass, layout: glass, safeTop: 59, safeLeading: 0, safeTrailing: 0)
        let expectedY = ProvenanceLoupeChrome.islandClearance(safeTop: 59, screenHeight: glass.height)
            + ProvenanceLoupeChrome.topGap
        XCTAssertEqual(origin.x, ProvenanceLoupeChrome.leadingInset, accuracy: 0.01)
        XCTAssertEqual(origin.y, expectedY, accuracy: 0.01)
    }

    func test_loupeChrome_safeReducedHeight_stillAppliesSafeTop() {
        // Build 1602 Fail: height shorter than glass must NOT drop safeTop (Island / Live Activity overlap).
        let screen = CGSize(width: 402, height: 874)
        let layout = CGSize(width: 402, height: 781)
        XCTAssertTrue(ProvenanceLoupeChrome.layoutAlreadyBelowIsland(screenHeight: screen.height,
                                                                     layoutHeight: layout.height))
        let chrome = ProvenanceLoupeChrome.layout(screen: screen, layout: layout, safeTop: 59)
        let buggyFrameMinY = ProvenanceLoupeChrome.buggyCenteredFrameMinY(
            screenHeight: screen.height, layoutHeight: layout.height)
        XCTAssertLessThan(buggyFrameMinY, 0, "centred full-tall frame overhangs above the safe layout")
        let expectedY = ProvenanceLoupeChrome.islandClearance(safeTop: 59, screenHeight: screen.height)
            + ProvenanceLoupeChrome.topGap
        XCTAssertEqual(chrome.origin.y, expectedY, accuracy: 0.01)
        XCTAssertGreaterThan(chrome.origin.y, ProvenanceLoupeChrome.topGap)
        XCTAssertTrue(ProvenanceLoupeChrome.isFullyVisible(chrome, in: layout))
    }

    func test_loupeChrome_islandClearance_floorsUnderReportedSafeTop() {
        let screen = CGSize(width: 402, height: 874)
        let floor = screen.height * ProvenanceLoupeChrome.islandHeightFloorFraction
        let chrome = ProvenanceLoupeChrome.layout(screen: screen, layout: screen, safeTop: 0)
        XCTAssertEqual(chrome.origin.y, floor + ProvenanceLoupeChrome.topGap, accuracy: 0.01,
                       "zero safeTop still clears Island via glass-fraction floor (laser-beam discipline)")
    }

    func test_presentation_provenanceHiddenWhenToggleOff_evenIfBrushWouldArm() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [], mode: "c", styleToken: "mosaic.square")
        let session = LightTableSession(store: s, defaults: defaults)
        try session.load()

        session.removeMode = true
        session.removeBrushMode = true
        session.showProvenance = false

        XCTAssertNil(ProvenanceOverlayPresentation.strip(
            isVisible: session.showProvenance,
            frame: try XCTUnwrap(session.currentNegativeFrame),
            clickName: { _ in nil }))
    }

    func test_presentation_provenanceVisibleWhenToggleOn_independentOfRemoveBrush() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [], mode: "c", styleToken: "mosaic.square")
        let session = LightTableSession(store: s, defaults: defaults)
        try session.load()

        session.removeMode = true
        session.removeBrushMode = true
        session.showProvenance = true

        XCTAssertNotNil(ProvenanceOverlayPresentation.strip(
            isVisible: session.showProvenance,
            frame: try XCTUnwrap(session.currentNegativeFrame),
            clickName: { _ in nil }))
    }

    func test_presentation_centreOnlyWhenVisible_rebindsOnPage() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [],
                               mode: "c", styleToken: "mosaic.square")
        _ = try s.putUndecided(original: img(), render: img(), faces: [],
                               mode: "i", styleToken: "paint.dots")
        let session = LightTableSession(store: s, defaults: defaults)
        try session.load()

        XCTAssertNil(ProvenanceOverlayPresentation.strip(
            isVisible: false,
            frame: try XCTUnwrap(session.currentNegativeFrame),
            clickName: { _ in nil }))

        session.showProvenance = true
        session.currentIndex = 0
        let first = try XCTUnwrap(ProvenanceOverlayPresentation.strip(
            isVisible: true,
            frame: try XCTUnwrap(session.currentNegativeFrame),
            clickName: { _ in nil }))
        session.currentIndex = 1
        let second = try XCTUnwrap(ProvenanceOverlayPresentation.loupe(
            isVisible: true,
            currentFrame: try XCTUnwrap(session.currentNegativeFrame),
            clickName: { _ in nil }))

        XCTAssertEqual(first.mode, "Capture")
        XCTAssertEqual(second.mode, "Import")
        XCTAssertNotEqual(ProvenancePillContent(summary: first), ProvenancePillContent(summary: second))
    }
}
