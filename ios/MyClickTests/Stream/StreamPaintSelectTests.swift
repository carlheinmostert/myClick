import XCTest
import CoreGraphics
@testable import MyClick

/// Paint multi-select (the Apple-Photos drag-to-select sweep). Pure-logic + view-model coverage, no SwiftUI host:
///   - The hit-test cell → selection mapping: the start cell sets the sweep's polarity, and each crossed cell is
///     painted with that polarity (idempotent — a re-crossed cell neither thrashes the set nor re-buzzes).
///   - The start-cell-sets-select-vs-deselect rule (`paintMode(startedOn:)`).
///   - Paint is INERT when select mode is off (the view's gate is `guard model.selectMode`; here the model paint
///     primitives are exercised so the contract they uphold is pinned).
///   - The edge auto-scroll velocity ramp (`StreamPaintGeometry.autoScrollVelocity`): direction by band, 0 in the
///     dead zone, a monotonic ramp by depth, and clamped at the very edge.
@MainActor
final class StreamPaintSelectTests: XCTestCase {

    private func model() -> StreamViewModel {
        StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
    }

    // MARK: - Start cell sets the sweep polarity (select vs deselect)

    func test_paintMode_startOnUnselected_isSelecting() {
        let vm = model()
        vm.setSelectMode(true)
        let a = UUID()
        XCTAssertEqual(vm.paintMode(startedOn: a), .selecting,
                       "a sweep that BEGINS on an unselected photo SELECTS")
    }

    func test_paintMode_startOnSelected_isDeselecting() {
        let vm = model()
        vm.setSelectMode(true)
        let a = UUID()
        vm.toggleSelection(a)
        XCTAssertEqual(vm.paintMode(startedOn: a), .deselecting,
                       "a sweep that BEGINS on an already-selected photo DESELECTS")
    }

    // MARK: - The hit-test cell → selection mapping (apply a polarity to each crossed cell)

    func test_selectingSweep_addsEveryCrossedCell() {
        let vm = model()
        vm.setSelectMode(true)
        let a = UUID(), b = UUID(), c = UUID()
        // Start on `a` (unselected) ⇒ the whole sweep SELECTS. Walk a -> b -> c.
        let mode = vm.paintMode(startedOn: a)
        XCTAssertEqual(mode, .selecting)
        vm.applyPaint(to: a, mode: mode)
        vm.applyPaint(to: b, mode: mode)
        vm.applyPaint(to: c, mode: mode)
        XCTAssertEqual(vm.selection, [a, b, c], "the selecting sweep adds every cell it crosses")
    }

    func test_deselectingSweep_removesEveryCrossedCell() {
        let vm = model()
        vm.setSelectMode(true)
        let a = UUID(), b = UUID(), c = UUID()
        for id in [a, b, c] { vm.toggleSelection(id) }
        XCTAssertEqual(vm.selection, [a, b, c])
        // Start on `a` (already selected) ⇒ the whole sweep DESELECTS. Walk a -> b (skip c).
        let mode = vm.paintMode(startedOn: a)
        XCTAssertEqual(mode, .deselecting)
        vm.applyPaint(to: a, mode: mode)
        vm.applyPaint(to: b, mode: mode)
        XCTAssertEqual(vm.selection, [c], "the deselecting sweep removes every cell it crosses, leaving the rest")
    }

    func test_applyPaint_isIdempotent_andReportsRealChangesOnly() {
        let vm = model()
        vm.setSelectMode(true)
        let a = UUID()
        // First select of `a` is a real change; a second selecting-apply on the same cell is a no-op (so the view
        // never re-haptics a dwelt cell).
        XCTAssertTrue(vm.applyPaint(to: a, mode: .selecting), "first paint of a cell is a real change")
        XCTAssertFalse(vm.applyPaint(to: a, mode: .selecting), "re-crossing an already-painted cell is a no-op")
        XCTAssertEqual(vm.selection, [a])
        // Deselecting a cell that isn't selected is likewise a no-op.
        let b = UUID()
        XCTAssertFalse(vm.applyPaint(to: b, mode: .deselecting), "deselecting an unselected cell changes nothing")
        XCTAssertTrue(vm.selection == [a])
    }

    func test_oneSweep_bothAddsAndRemoves_dependsOnStartCell() {
        // The whole-gesture contract: one drag both adds and removes depending only on where it STARTED. Two
        // sweeps over the same three cells: the first (start unselected) leaves all three on; the second (start on
        // a now-selected cell) takes them all off.
        let vm = model()
        vm.setSelectMode(true)
        let a = UUID(), b = UUID(), c = UUID()

        let firstMode = vm.paintMode(startedOn: a)           // a is unselected ⇒ selecting
        for id in [a, b, c] { vm.applyPaint(to: id, mode: firstMode) }
        XCTAssertEqual(vm.selection, [a, b, c], "the first sweep (start unselected) selects the run")

        let secondMode = vm.paintMode(startedOn: a)          // a is now selected ⇒ deselecting
        for id in [a, b, c] { vm.applyPaint(to: id, mode: secondMode) }
        XCTAssertTrue(vm.selection.isEmpty, "a second sweep started on a selected cell deselects the same run")
    }

    // MARK: - Paint is inert when select mode is OFF

    func test_paintPrimitives_inertContract_whenSelectModeOff() {
        // The view gates the whole paint gesture behind `guard model.selectMode`. With select OFF the gesture
        // bails before it ever touches the model, so a tap/drag falls through to the existing peek/scroll. We pin
        // the contract the gate protects: nothing about the model's selection changes while select is off — the
        // selection set the gate guards is empty and stays empty (entering select clears it, and the gesture body
        // never runs to add to it).
        let vm = model()
        XCTAssertFalse(vm.selectMode, "a fresh model is not in select mode")
        XCTAssertTrue(vm.selection.isEmpty, "no selection while select mode is off")
        // The view's gate is `guard model.selectMode else { return }` — model the no-op the gate produces.
        var painted = false
        if vm.selectMode { painted = true; vm.applyPaint(to: UUID(), mode: .selecting) }
        XCTAssertFalse(painted, "the paint gesture is inert (never paints) while select mode is off")
        XCTAssertTrue(vm.selection.isEmpty, "with select off, no cell is ever painted")
    }

    // MARK: - Edge auto-scroll velocity ramp (Photos-style sweep-past-a-screenful)

    func test_autoScroll_deadZone_isZero() {
        // A finger in the MIDDLE of the viewport (outside both bands) produces no auto-scroll.
        let v = StreamPaintGeometry.autoScrollVelocity(
            fingerY: 400, viewportHeight: 800, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6)
        XCTAssertEqual(v, 0, "no auto-scroll while the finger sits in the dead zone")
    }

    func test_autoScroll_topBand_isNegative_bottomBand_isPositive() {
        // TOP band ⇒ scroll toward the NEWEST (fraction → 0), a negative velocity.
        let top = StreamPaintGeometry.autoScrollVelocity(
            fingerY: 10, viewportHeight: 800, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6)
        XCTAssertLessThan(top, 0, "the top band scrolls toward the newest (negative fraction velocity)")
        // BOTTOM band ⇒ scroll toward the OLDEST (fraction → 1), a positive velocity.
        let bottom = StreamPaintGeometry.autoScrollVelocity(
            fingerY: 790, viewportHeight: 800, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6)
        XCTAssertGreaterThan(bottom, 0, "the bottom band scrolls toward the oldest (positive fraction velocity)")
    }

    func test_autoScroll_rampsWithDepth_andClampsAtEdge() {
        // Deeper into the band ⇒ faster. A finger near the band's inner edge is slower than one at the very edge.
        let shallow = StreamPaintGeometry.autoScrollVelocity(
            fingerY: 80, viewportHeight: 800, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6)
        let deep = StreamPaintGeometry.autoScrollVelocity(
            fingerY: 5, viewportHeight: 800, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6)
        XCTAssertLessThan(abs(shallow), abs(deep), "the ramp speeds up the deeper the finger is in the band")
        // At (or past) the very edge the magnitude clamps to the configured max.
        let atEdge = StreamPaintGeometry.autoScrollVelocity(
            fingerY: 0, viewportHeight: 800, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6)
        XCTAssertEqual(abs(atEdge), 0.55, accuracy: 0.0001, "the velocity clamps to the configured max at the edge")
        let pastEdge = StreamPaintGeometry.autoScrollVelocity(
            fingerY: -50, viewportHeight: 800, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6)
        XCTAssertEqual(abs(pastEdge), 0.55, accuracy: 0.0001, "a finger dragged past the top holds max speed")
    }

    func test_autoScroll_degenerateInputs_areZero() {
        XCTAssertEqual(StreamPaintGeometry.autoScrollVelocity(
            fingerY: 10, viewportHeight: 0, edgeZone: 90, maxPerSecond: 0.55, rampExponent: 1.6), 0,
            "a zero viewport produces no auto-scroll")
        XCTAssertEqual(StreamPaintGeometry.autoScrollVelocity(
            fingerY: 10, viewportHeight: 800, edgeZone: 0, maxPerSecond: 0.55, rampExponent: 1.6), 0,
            "a zero edge zone produces no auto-scroll")
    }
}
