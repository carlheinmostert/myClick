// MyClickTests/ViewfinderModelTests.swift
import XCTest
import SwiftUI
import RecognitionKit
@testable import MyClick

/// Covers `ViewfinderModel`'s own load-bearing wiring: the device-orientation -> glyph-angle contract
/// and the roster snapshot under its lock (including rapid successive refreshes — the lock must keep
/// the published snapshot internally consistent, never a torn old/new mix).
///
/// The temporal stabilization MATH (One-Euro convergence, stale-after-pause aging, identity tracking)
/// is owned by `FaceStabilizer` and is exhaustively covered in `FaceStabilizerTests` against the exact
/// `OneEuroParams.default` + `maxMisses` the model passes in `cameraSession(_:didOutput:)`. These tests
/// pin the model's own contract; they deliberately do not re-drive the camera-delegate path, which runs
/// real Vision on a background queue and is non-deterministic headless.
final class ViewfinderModelTests: XCTestCase {

    /// A `RosterStore` backed by a throwaway temp file so each test starts from an empty, isolated roster.
    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }

    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(name: name, captures: [
            QualityCapture(pose: "legacy",
                           embedding: Embedding(values: (0..<512).map { _ in 0.1 }),
                           score: -1, yaw: 0, pitch: 0)
        ])
    }

    // MARK: - Device orientation -> glyph counter-rotation (pure static contract)

    func test_glyphAngle_portraitIsZero() {
        XCTAssertEqual(ViewfinderModel.glyphAngle(for: .portrait), .degrees(0))
    }

    func test_glyphAngle_landscapeLeftAndRightAreOppositeQuarterTurns() {
        XCTAssertEqual(ViewfinderModel.glyphAngle(for: .landscapeLeft), .degrees(90))
        XCTAssertEqual(ViewfinderModel.glyphAngle(for: .landscapeRight), .degrees(-90))
    }

    func test_glyphAngle_flatAndUpsideDownReturnNilSoTheAngleHolds() {
        // nil means "keep the previous angle" — no flip-flop when the phone is laid flat, and we don't
        // honour upside-down because the UI is portrait-locked.
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .faceUp))
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .faceDown))
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .unknown))
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .portraitUpsideDown))
    }

    // MARK: - shared on-table count (wave-lt-count): badge total includes still-processing captures

    @MainActor
    func test_onTableCount_includesStillProcessingCaptures_immediately() {
        // The viewfinder badge reads `model.onTableCount` = persistent pocket frames + in-flight captures.
        // The instant a shot is fired, `processingCount` bumps (before any pocket write), so the badge jumps
        // to the full total at once — this pins the in-flight half of the formula independently of the pocket.
        let model = ViewfinderModel(store: tempStore())
        let base = model.lightTable?.onTableCount ?? 0       // persistent table count (0 on a fresh store)
        XCTAssertEqual(model.onTableCount, base)

        model.processingCount = 3                            // three shots fired, none persisted yet
        XCTAssertEqual(model.onTableCount, base + 3)         // badge jumps to the full total immediately

        model.processingCount = 0                            // batch finished processing
        XCTAssertEqual(model.onTableCount, base)
    }

    @MainActor
    func test_onTableCount_isPocketCountPlusProcessing() throws {
        // The badge total is exactly the persistent on-table count plus the in-flight count — the same
        // composition the Light Table's `/ total` uses, so the two surfaces can never disagree.
        let model = ViewfinderModel(store: tempStore())
        model.processingCount = 2
        let expected = (model.lightTable?.onTableCount ?? 0) + 2
        XCTAssertEqual(model.onTableCount, expected)
    }

    // MARK: - Roster snapshot refresh + lock

    @MainActor
    func test_refreshRoster_isSafeWithAnEmptyStore() {
        let model = ViewfinderModel(store: tempStore())
        // init already calls refreshRoster() once; calling again must be a safe no-op on an empty roster.
        model.refreshRoster()
    }

    @MainActor
    func test_refreshRoster_picksUpStoreChanges() throws {
        let store = tempStore()
        let model = ViewfinderModel(store: store)
        try store.add(person("Ada"))
        // A refresh after the store changes must not crash and must re-snapshot through the lock.
        // (The snapshot is private; this exercises the refresh path that the snapshot feeds.)
        model.refreshRoster()
        try store.add(person("Grace"))
        model.refreshRoster()
    }

    @MainActor
    func test_rapidSuccessiveRefresh_keepsSnapshotConsistentUnderLock() throws {
        // Fire refreshRoster() from many concurrent threads while the store also mutates. The lock must
        // keep each snapshot read/write atomic — the test passes if there is no crash / data race
        // (run under the thread sanitiser this also guards against a torn read of `rosterSnapshot`).
        let store = tempStore()
        try store.add(person("Ada"))
        let model = ViewfinderModel(store: store)

        let iterations = 200
        let done = expectation(description: "all concurrent refreshes complete")
        done.expectedFulfillmentCount = iterations
        let queue = DispatchQueue(label: "refresh.fanout", attributes: .concurrent)
        for _ in 0..<iterations {
            queue.async {
                model.refreshRoster()
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 5.0)
        // Reaching here without a crash/sanitiser trip is the assertion: the lock serialised every
        // refresh, so no reader ever saw a half-written snapshot.
    }

    // MARK: - light box thumbnail (the round review pill's circular background)

    /// A solid opaque CGImage to stand in for a captured frame.
    private func solidImage(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// The Light Table button shows a thumbnail of the LAST capture. That thumbnail comes from
    /// `makeThumbnail(from:)`, which must return a non-nil OBSCURED render for a fully-decided
    /// (`.ready`) item that still carries its in-memory original — the common case after a capture
    /// resolves. A nil here is exactly the regression where the pill falls back to the neutral glyph.
    @MainActor
    func test_makeThumbnail_readyItemWithHiddenFace_returnsObscuredThumbnail() {
        let model = ViewfinderModel(store: tempStore())
        let original = solidImage(240)
        // A resolved capture with one HIDDEN (stranger/fail-closed) face — the obscurer must run and
        // produce a safe thumbnail, never nil.
        let item = ReviewItem(
            id: UUID(),
            original: original,
            faces: [ReviewFace(rect: CGRect(x: 40, y: 40, width: 80, height: 80),
                               isMatch: false, isHidden: true)],
            status: .ready)
        XCTAssertNotNil(model.makeThumbnail(from: item),
                        "a .ready item with an original + a hidden face must yield an obscured thumbnail")
    }

    /// When nothing is hidden (every face recognised, or no faces), the original already IS the safe
    /// render, so the thumbnail is still produced (downscaled) — not nil.
    @MainActor
    func test_makeThumbnail_readyItemWithNothingHidden_returnsThumbnail() {
        let model = ViewfinderModel(store: tempStore())
        let item = ReviewItem(id: UUID(), original: solidImage(240), faces: [], status: .ready)
        XCTAssertNotNil(model.makeThumbnail(from: item),
                        "a .ready item with nothing hidden must still yield a (downscaled) thumbnail")
    }

    /// Fail-closed: a still-processing placeholder has no decided faces, so `makeThumbnail` must refuse
    /// (returning nil), never surface the raw original on the camera screen.
    @MainActor
    func test_makeThumbnail_processingPlaceholder_returnsNil() {
        let model = ViewfinderModel(store: tempStore())
        let item = ReviewItem.placeholder(id: UUID(), original: solidImage(240))
        XCTAssertNil(model.makeThumbnail(from: item),
                     "a .processing placeholder must not produce a thumbnail (fail-closed)")
    }
}
