import XCTest
import CoreGraphics
@testable import MyClick

/// The Light Table's SHARED pill-toggle state lives on the SESSION (one source of truth both the strip and the
/// loupe read), with the agreed defaults, and the markers toggle is fail-closed (it never mutates face state).
@MainActor
final class SharedToggleStateTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    /// A throwaway UserDefaults suite per test, so the AH11 toggle persistence (written on every change) never
    /// leaks across tests and the default assertions stay clean.
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("toggle-\(UUID().uuidString)")
        suiteName = "toggle-tests-\(UUID().uuidString)"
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
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }
    /// A session wired to the per-test defaults suite (so the AH11 persistence is isolated).
    private func makeSession(_ s: EncryptedPocketStore? = nil) throws -> LightTableSession {
        LightTableSession(store: try s ?? store(), defaults: defaults)
    }

    func test_defaults_markersOn_manualObscureOff_provenanceOff() throws {
        let session = try makeSession()
        XCTAssertTrue(session.showMarkers)            // footprint visible by default (privacy-safe, informative)
        XCTAssertFalse(session.manualObscureMode)     // browsing by default — never starts in placement mode
        XCTAssertFalse(session.showProvenance)        // presentation opt-in — never start with photo metadata shown
    }

    func test_toggleState_isSharedAcrossSurfaces_oneSourceOfTruth() throws {
        // Both the strip view and the loupe view hold the SAME `session`, so a flip on one is seen by the
        // other. We model both "reads" as reads of the one session property.
        let session = try makeSession()
        session.manualObscureMode = true
        let stripRead = session.manualObscureMode
        let loupeRead = session.manualObscureMode
        XCTAssertTrue(stripRead && loupeRead)
        session.manualObscureMode = false
        XCTAssertFalse(session.manualObscureMode)
    }

    func test_togglingMarkers_doesNotMutateFaceState_failClosed() throws {
        // Hiding markers must NEVER change a face's hidden/obscured state — it only gates a stroke in the view.
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(),
                               faces: [FaceRecord(rect: CGRect(x: 0, y: 0, width: 4, height: 4),
                                                  isMatch: false, isHidden: true, source: "detected", shape: "rect")])
        let session = try makeSession(s)
        try session.load()
        let facesBefore = session.visibleFrames.flatMap { $0.faces.map(\.isHidden) }

        session.showMarkers = false
        session.showMarkers = true
        let facesAfter = session.visibleFrames.flatMap { $0.faces.map(\.isHidden) }
        XCTAssertEqual(facesBefore, facesAfter)   // face obscure state untouched by the markers toggle
        XCTAssertEqual(facesBefore, [true])
    }

    func test_togglingMarkers_doesNotChangeObscuredRenderContract_atRenderLevel() throws {
        // RENDER-LEVEL pin (Fix 4c): the obscured render is produced from the set of HIDDEN-face rects (the
        // exact `blurRects` the obscurer consumes — `editFaces.filter { $0.isHidden }.map(\.rect)`). The MARKERS
        // toggle gates only a VISUAL stroke; it must NEVER change that hidden-rect set, so the bytes the obscurer
        // would render are identical whether markers are on or off. We model the render contract as the ordered
        // (rect + isHidden) fingerprint of every face on the table and assert it is invariant under toggling.
        let s = try store()
        // A mixed frame: one HIDDEN (obscured) detected face, one VISIBLE (kept/revealed) detected face, plus a
        // HIDDEN manual ellipse — so the contract covers all the cases the obscurer distinguishes.
        _ = try s.putUndecided(
            original: img(), render: img(),
            faces: [
                FaceRecord(rect: CGRect(x: 0, y: 0, width: 4, height: 4),
                           isMatch: false, isHidden: true, source: "detected", shape: "rect"),
                FaceRecord(rect: CGRect(x: 2, y: 2, width: 3, height: 3),
                           isMatch: true, isHidden: false, source: "detected", shape: "rect"),
                FaceRecord(rect: CGRect(x: 1, y: 5, width: 2, height: 2),
                           isMatch: false, isHidden: true, source: "manual", shape: "ellipse"),
            ])
        let session = try makeSession(s)
        try session.load()

        // The render contract = the hidden-face rects fed to the obscurer (what actually defines the bytes).
        func obscureContract() -> [CGRect] {
            session.visibleFrames.flatMap { $0.faces.filter(\.isHidden).map(\.rect) }
        }
        // And the full ordered fingerprint, to catch any reordering / reveal as well as a hide.
        func renderFingerprint() -> [String] {
            session.visibleFrames.flatMap { f in
                f.faces.map { "\($0.rect.minX),\($0.rect.minY),\($0.rect.width),\($0.rect.height):\($0.isHidden)" }
            }
        }

        let contractBefore = obscureContract()
        let fingerprintBefore = renderFingerprint()
        XCTAssertEqual(contractBefore.count, 2)   // two HIDDEN faces define the obscured render; the kept one doesn't

        // Flip markers off, on, off — the visual stroke gate only.
        session.showMarkers = false
        session.showMarkers = true
        session.showMarkers = false

        XCTAssertEqual(obscureContract(), contractBefore)        // hidden-rect set (the obscurer input) unchanged
        XCTAssertEqual(renderFingerprint(), fingerprintBefore)   // and no face's hidden-state / rect moved at all
    }

    func test_surfaceDeactivate_keepsToggleState_ah11() throws {
        // AH11 — closing the table NO LONGER resets Blur to OFF; the user's last toggle state is remembered.
        let session = try makeSession()
        session.setSurfaceActive(true)
        session.manualObscureMode = true
        session.showMarkers = false
        session.setSurfaceActive(false)
        XCTAssertTrue(session.manualObscureMode)    // persists across close (no reset)
        XCTAssertFalse(session.showMarkers)
    }

    func test_toggles_persistAcrossSessions_ah11() throws {
        // A relaunch is modelled as a NEW session reading the SAME defaults suite: it restores the last state.
        let s = try store()
        let first = try makeSession(s)
        first.manualObscureMode = true
        first.showMarkers = false

        let reopened = try makeSession(s)
        XCTAssertTrue(reopened.manualObscureMode)   // Blur remembered
        XCTAssertFalse(reopened.showMarkers)        // Face Markers remembered
    }

    func test_provenanceToggle_persistsAcrossSessions() throws {
        let s = try store()
        let first = try makeSession(s)
        first.showProvenance = true

        XCTAssertTrue(try makeSession(s).showProvenance)
    }

    func test_lightTableMisc_provenanceToggleReadsAndMutatesLiveState() {
        var shown = false
        let chrome = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            provenanceOn: { shown }, toggleProvenance: { shown.toggle() },
            stylesSelected: { .mosaic(.square) }, appDefaultStyle: { .mosaic(.square) }, applyStyle: { _ in },
            dofOn: { false }, applyFocus: {}, dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, armRemovePerson: {}, disarmRemovePerson: {}, removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {}, shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))

        let node = chrome.nodes.first { $0.id.hasSuffix(".misc") }?.children
            .first { $0.id.hasSuffix(".provenance") }
        XCTAssertEqual(node?.kind, .toggle)
        XCTAssertFalse(node?.isOn() ?? true)
        node?.activate()
        XCTAssertTrue(node?.isOn() ?? false)
    }

    func test_provenanceToggle_doesNotChangeReviewedRenderOrFaces() throws {
        let s = try store()
        _ = try s.putUndecided(
            original: img(), render: img(),
            faces: [FaceRecord(rect: .zero, isMatch: false, isHidden: true, source: "detected", shape: "rect")])
        let session = try makeSession(s)
        try session.load()

        let before = session.visibleFrames[0]
        let renderBefore = ObjectIdentifier(before.displayRender)
        let facesBefore = before.faces
        session.showProvenance = true
        session.showProvenance = false
        let after = session.visibleFrames[0]

        XCTAssertEqual(ObjectIdentifier(after.displayRender), renderBefore)
        XCTAssertEqual(after.faces, facesBefore)
    }

    func test_provenanceSummary_isIdentityFreeAndUsesOnlyResolvedClickNames() throws {
        let capture = UUID()
        let unresolved = UUID()
        let frame = LightTableFrame(
            id: UUID(), thumbnail: img(), contributingClickIDs: [capture, unresolved, capture],
            mode: "c", styleToken: "mosaic.hex",
            faces: [
                FaceRecord(rect: .zero, isMatch: true, isHidden: false, source: "detected", shape: "rect",
                           name: "Must not appear", personID: UUID()),
                FaceRecord(rect: .zero, isMatch: false, isHidden: true, source: "detected", shape: "rect"),
                FaceRecord(rect: .zero, isMatch: false, isHidden: false, source: "detected", shape: "rect",
                           isRemoved: true),
            ],
            createdAt: Date(timeIntervalSince1970: 0))

        let summary = ProvenanceOverlaySummary(frame: frame, clickName: { $0 == capture ? "Greenfield 3B" : nil })

        XCTAssertEqual(summary.mode, "Capture")
        XCTAssertEqual(summary.style, "Mosaic (hex)")
        XCTAssertEqual(summary.kept, 1)
        XCTAssertEqual(summary.obscured, 1)
        XCTAssertEqual(summary.removed, 1)
        XCTAssertEqual(summary.clickNames, ["Greenfield 3B"])
        XCTAssertFalse(summary.accessibilityLabel.contains("Must not appear"))
        XCTAssertFalse(summary.accessibilityLabel.contains(capture.uuidString))
    }

    func test_provenanceSummary_faceCategoriesAreMutuallyExclusive() throws {
        let faces = [
            FaceRecord(rect: .zero, isMatch: true, isHidden: false, source: "detected", shape: "rect"),
            FaceRecord(rect: .zero, isMatch: false, isHidden: true, source: "detected", shape: "rect"),
            // A removed recognised person is Removed only — never also Kept.
            FaceRecord(rect: .zero, isMatch: true, isHidden: false, source: "detected", shape: "rect",
                       isRemoved: true),
            // Removed also wins over the hidden bit, so this is not also Obscured.
            FaceRecord(rect: .zero, isMatch: true, isHidden: true, source: "detected", shape: "rect",
                       isRemoved: true),
        ]
        let frame = LightTableFrame(id: UUID(), thumbnail: img(), contributingClickIDs: [], faces: faces)

        let summary = ProvenanceOverlaySummary(frame: frame, clickName: { _ in nil })

        XCTAssertEqual(summary.kept, 1)
        XCTAssertEqual(summary.obscured, 1)
        XCTAssertEqual(summary.removed, 2)
        XCTAssertEqual(summary.kept + summary.obscured + summary.removed, faces.count)
    }

    func test_provenancePresentation_offGatesStripAndLoupe() throws {
        let frame = LightTableFrame(id: UUID(), thumbnail: img(), contributingClickIDs: [])

        XCTAssertNil(ProvenanceOverlayPresentation.strip(isVisible: false, frame: frame, clickName: { _ in nil }))
        XCTAssertNil(ProvenanceOverlayPresentation.loupe(isVisible: false, currentFrame: frame,
                                                         clickName: { _ in nil }))
    }

    func test_provenancePresentation_stripAndLoupeRebindWhenCurrentPhotoChanges() throws {
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(), faces: [],
                               mode: "c", styleToken: "mosaic.square")
        _ = try s.putUndecided(
            original: img(), render: img(),
            faces: [FaceRecord(rect: .zero, isMatch: false, isHidden: true,
                               source: "detected", shape: "rect")],
            mode: "i", styleToken: "sticker.heart")
        let session = try makeSession(s)
        try session.load()

        session.currentIndex = 0
        let first = try XCTUnwrap(session.currentNegativeFrame)
        let stripBefore = try XCTUnwrap(
            ProvenanceOverlayPresentation.strip(isVisible: true, frame: first, clickName: { _ in nil }))
        let loupeBefore = try XCTUnwrap(
            ProvenanceOverlayPresentation.loupe(isVisible: true, currentFrame: first, clickName: { _ in nil }))
        session.currentIndex = 1
        let second = try XCTUnwrap(session.currentNegativeFrame)
        let stripAfter = try XCTUnwrap(
            ProvenanceOverlayPresentation.strip(isVisible: true, frame: second, clickName: { _ in nil }))
        let loupeAfter = try XCTUnwrap(
            ProvenanceOverlayPresentation.loupe(isVisible: true, currentFrame: second, clickName: { _ in nil }))

        XCTAssertNotEqual(stripBefore, stripAfter)
        XCTAssertEqual(stripBefore, loupeBefore)
        XCTAssertEqual(stripAfter, loupeAfter)
        XCTAssertEqual(stripBefore.mode, "Capture")
        XCTAssertEqual(stripBefore.style, "Mosaic")
        XCTAssertEqual(stripAfter.mode, "Import")
        XCTAssertEqual(stripAfter.style, "Sticker")
        XCTAssertEqual(stripAfter.obscured, 1)
        XCTAssertEqual(stripAfter.timestamp, second.createdAt)
    }

    func test_provenanceSummary_omitsUnknownModeRatherThanInventingOne() throws {
        let frame = LightTableFrame(id: UUID(), thumbnail: img(), contributingClickIDs: [],
                                    mode: "unexpected", faces: [],
                                    createdAt: Date(timeIntervalSince1970: 0))

        XCTAssertNil(ProvenanceOverlaySummary(frame: frame, clickName: { _ in nil }).mode)
    }
}
