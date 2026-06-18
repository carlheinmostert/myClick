#if DEBUG
import XCTest
import CoreGraphics
@testable import MyClick

/// THE DRAG-MEMORY RIG TEST (issue #153 item 14, Lane A — the Jetsam fix; rig DRAG-MEMORY, wave-7).
///
/// Drives the loupe's REAL per-tick handle-drag law (`MarkerDrag.handleStep`, the SAME function the editor's
/// `applyHandleDrag` calls) tick-by-tick over a REAL `LightTableSession` backed by a REAL `EncryptedPocketStore`,
/// against a REAL device-shaped 3024×4032 original with TWO manual faces, using the REAL `SegmentationObscurer` and
/// the REAL `applyFaceFix` persist path. Proves the Lane-A invariants end-to-end with live measurements:
///   (a) the outline tracks every tick (rect grabs differ across start / interior / end);
///   (b) the obscure-invocation counter is 0 during the drag and exactly 1 after release;
///   (c) peak phys_footprint stays under 600 MB and returns near baseline after release;
///   (d) the persisted face rect equals the final drag position (store read-back);
///   (e) delete is clean (two fast taps == one removal, the session survives).
/// Repeated for a RESIZE drag (a)–(c).
///
/// HARDWARE-DEPENDENT (the `SegmentationObscurer` runs a Vision person-segmentation pass + Core Image composite),
/// so it joins the device/sim-GPU quarantine list and is skipped on the headless CI runner — exactly like the
/// other Vision/CoreML suites. The rig operator runs it explicitly on the booted iPhone 17 Pro sim.
final class InspectHandleDragRigTests: XCTestCase {

    /// The footprint ceiling for the whole drag (item 14 (c)). The pre-fix per-tick re-obscure ballooned to
    /// ~1.7 GB and killed the app; the deferred path should hold the peak far under this.
    private let footprintCeilingMB: Double = 600

    /// "Near baseline after release" — the footprint may legitimately rise by the cost of the single final render
    /// (one 3024×4032 buffer ≈ 48 MB) plus allocator slack, but must not stay ballooned. A generous band that a
    /// per-tick leak (hundreds of MB) would blow straight through.
    private let nearBaselineBandMB: Double = 250

    private let evidenceDir = "/tmp/lt-wave7-rig"

    @MainActor
    func test_dragMemory_move() throws {
        // A long diagonal MOVE drag — well clear of the seed so the rect genuinely travels.
        let result = try InspectHandleDragRig.run(kind: .move, ticks: 600,
                                                  totalTranslation: CGSize(width: 140, height: 90))
        assertCommon(result, scenario: "move")
        // (d) persisted rect == final drag position (move-specific: the rect MOVED from its seed).
        assertPersistedEqualsFinal(result)
        XCTAssertNotEqual(result.seedRect, result.finalDragRect, "a move must change the rect's origin")
        // (e) delete clean.
        XCTAssertTrue(result.deleteCleanOneRemoved, "two fast taps must remove exactly ONE face")
        XCTAssertTrue(result.appAliveAfterDelete, "the session must survive the delete (no trap)")
        XCTAssertTrue(result.secondManualSurvives, "the OTHER manual face must be untouched by drag + delete")
        try writeEvidence(result, name: "move")
    }

    @MainActor
    func test_dragMemory_resize() throws {
        // A grow RESIZE drag — bottom-right expansion from the held top-left corner.
        let result = try InspectHandleDragRig.run(kind: .resize, ticks: 600,
                                                  totalTranslation: CGSize(width: 120, height: 120))
        assertCommon(result, scenario: "resize")
        // (a)–(c) are the resize repeat per the brief; the persist read-back is asserted too for completeness.
        assertPersistedEqualsFinal(result)
        XCTAssertGreaterThan(result.finalDragRect[2], result.seedRect[2], "a grow resize must widen the rect")
        XCTAssertGreaterThan(result.finalDragRect[3], result.seedRect[3], "a grow resize must heighten the rect")
        try writeEvidence(result, name: "resize")
    }

    // MARK: - shared assertions

    @MainActor
    private func assertCommon(_ r: InspectHandleDragRig.Result, scenario: String) {
        // (a) the outline tracked every tick — at least 3 interior grabs, and they MUST differ (the rect moved).
        XCTAssertGreaterThanOrEqual(r.outlineFrames.count, 5, "[\(scenario)] need start + 3 interior + end grabs")
        let xs = Set(r.outlineFrames.map { $0.x })
        let ys = Set(r.outlineFrames.map { $0.y })
        let ws = Set(r.outlineFrames.map { $0.w })
        let hs = Set(r.outlineFrames.map { $0.h })
        XCTAssertTrue(xs.count > 1 || ys.count > 1 || ws.count > 1 || hs.count > 1,
                      "[\(scenario)] the outline rect must CHANGE across ticks (it tracked the finger)")
        // The interior grabs must be MONOTONE-ish along the drag — not all identical, proving continuous tracking.
        XCTAssertNotEqual(r.outlineFrames.first.map { [$0.x, $0.y, $0.w, $0.h] },
                          r.outlineFrames.last.map { [$0.x, $0.y, $0.w, $0.h] },
                          "[\(scenario)] first and last outline grabs must differ")

        // (b) obscure counter: 0 during the drag, exactly 1 after release.
        XCTAssertEqual(r.obscureCountDuring, 0,
                       "[\(scenario)] NO re-obscure may run during the continuous drag (the Jetsam trigger)")
        XCTAssertEqual(r.obscureCountAfter - r.obscureCountBefore, 1,
                       "[\(scenario)] exactly ONE re-obscure on release — never per-tick")

        // (c) footprint: peak under the ceiling, and back near baseline after release.
        XCTAssertGreaterThan(r.baselineMB, 0, "[\(scenario)] footprint probe must return a real reading")
        XCTAssertLessThan(r.peakMB, footprintCeilingMB,
                          "[\(scenario)] peak footprint \(r.peakMB)MB must stay under \(footprintCeilingMB)MB")
        XCTAssertLessThan(r.afterReleaseMB - r.baselineMB, nearBaselineBandMB,
                          "[\(scenario)] footprint must return near baseline after release (no per-tick leak)")
        XCTAssertEqual(r.footprintSamples.count, 5, "[\(scenario)] one footprint sample per simulated second")
    }

    private func assertPersistedEqualsFinal(_ r: InspectHandleDragRig.Result) {
        for axis in 0..<4 {
            XCTAssertEqual(r.persistedRect[axis], r.finalDragRect[axis], accuracy: 1.0,
                           "persisted rect axis \(axis) must equal the released drag position")
        }
    }

    // MARK: - evidence

    private func writeEvidence(_ r: InspectHandleDragRig.Result, name: String) throws {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: evidenceDir).appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(r)
        try data.write(to: dir.appendingPathComponent("result.json"))
        print("[DRAG-MEMORY/\(name)] baseline=\(r.baselineMB)MB peak=\(r.peakMB)MB afterRelease=\(r.afterReleaseMB)MB " +
              "obscureDuring=\(r.obscureCountDuring) obscureDelta=\(r.obscureCountAfter - r.obscureCountBefore) " +
              "persisted=\(r.persistedRect) final=\(r.finalDragRect)")
    }
}
#endif
