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

    func test_stripCentrePlate_mountsProvenanceIndependentlyOfBrush() {
        XCTAssertTrue(StripCentrePlateProvenance.mountsOverlay(isCentre: true, hasSummary: true))
        XCTAssertFalse(StripCentrePlateProvenance.mountsOverlay(isCentre: false, hasSummary: true))
        XCTAssertFalse(StripCentrePlateProvenance.mountsOverlay(isCentre: true, hasSummary: false))
    }

    // MARK: - X30 loupe safe-area clamping

    func test_loupeChrome_layout_insetsBySafeAreaOnDeviceTruth() {
        // iPhone 17 Pro class: real glass ~402pt wide, host safe top ~59pt (Dynamic Island).
        let layout = ProvenanceLoupeChrome.layout(screenWidth: 402, safeTop: 59,
                                                  safeLeading: 0, safeTrailing: 0)
        XCTAssertEqual(layout.topInset, 59 + ProvenanceLoupeChrome.topGap)
        XCTAssertEqual(layout.leadingInset, ProvenanceLoupeChrome.leadingInset)
        XCTAssertEqual(layout.maxWidth, 402 - ProvenanceLoupeChrome.leadingInset - ProvenanceLoupeChrome.trailingInset)
    }

    func test_loupeChrome_layout_phantomWidthWouldClip_withoutDeviceTruth() {
        // Nested reader lie from -LoupeDiagnostic: ~583.5pt phantom width — pill mounted there at x=12
        // sits ~90pt left of real glass. Device-true layout uses 402pt so maxWidth stays on-screen.
        let phantom = ProvenanceLoupeChrome.layout(screenWidth: 583.5, safeTop: 0)
        let truth = ProvenanceLoupeChrome.layout(screenWidth: 402, safeTop: 59)
        XCTAssertGreaterThan(phantom.maxWidth, truth.maxWidth,
                             "phantom basis overstates readable width — the device bug")
        XCTAssertEqual(truth.topInset, 69, "safe top + gap clears Dynamic Island")
        XCTAssertLessThan(truth.maxWidth, 402, "pill band stays inside true glass")
    }

    func test_loupeChrome_layout_respectsHorizontalSafeInsets() {
        let layout = ProvenanceLoupeChrome.layout(screenWidth: 402, safeTop: 50,
                                                  safeLeading: 8, safeTrailing: 16)
        XCTAssertEqual(layout.leadingInset, 8 + ProvenanceLoupeChrome.leadingInset)
        XCTAssertEqual(layout.maxWidth, 402 - layout.leadingInset - 16 - ProvenanceLoupeChrome.trailingInset)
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
