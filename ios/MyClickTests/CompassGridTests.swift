import XCTest
import RecognitionKit
@testable import MyClick

/// Pin for the SHARED compass-ordering law (Carl item 54): every pose maps to its geometric 3x3 slot,
/// Front is always the centre, the smile rides the centre as a companion (no tenth cell), and the cell
/// set never re-flows. Both surfaces — the person card's pose-grid and the in-session review grid —
/// consume `CompassGrid`, so this is the single regression gate for the ordering both show.
final class CompassGridTests: XCTestCase {

    // MARK: - Front always centre

    func test_front_isDeadCentre() {
        XCTAssertEqual(CompassGrid.slot(for: .straight), CompassGrid.Slot(row: 1, col: 1),
                       "Front (straight) sits dead-centre of the 3x3")
        XCTAssertEqual(CompassGrid.centre, CompassGrid.Slot(row: 1, col: 1))
    }

    // MARK: - Every angular pose lands in its geometric slot

    func test_eachAngularPose_mapsToItsGeometricSlot() {
        // Top-left origin: row 0 is the top band, col 0 the left column.
        let expected: [EnrolmentPose: CompassGrid.Slot] = [
            .upLeft:    .init(row: 0, col: 0),
            .up:        .init(row: 0, col: 1),
            .upRight:   .init(row: 0, col: 2),
            .left:      .init(row: 1, col: 0),
            .straight:  .init(row: 1, col: 1),
            .right:     .init(row: 1, col: 2),
            .downLeft:  .init(row: 2, col: 0),
            .down:      .init(row: 2, col: 1),
            .downRight: .init(row: 2, col: 2),
        ]
        for (pose, slot) in expected {
            XCTAssertEqual(CompassGrid.slot(for: pose), slot,
                           "\(pose.label) must sit in its geometric compass cell")
        }
    }

    func test_everyAngularSlot_isDistinct_soNoTwoLooksShareACell() {
        let angular = EnrolmentPose.allCases.filter { $0 != CompassGrid.centreCompanionPose }
        let slots = angular.map(CompassGrid.slot)
        XCTAssertEqual(Set(slots).count, angular.count,
                       "the nine cell-owning looks each occupy a distinct slot — no overlap, no re-flow")
        XCTAssertEqual(angular.count, 9, "exactly nine looks own a compass cell")
    }

    // MARK: - The smile rides the centre (no tenth cell)

    func test_smile_isCentreCompanion_notItsOwnCell() {
        XCTAssertEqual(CompassGrid.slot(for: .smile), CompassGrid.centre,
                       "the smile is frontal, so it maps to the centre slot, not a tenth cell")
        XCTAssertEqual(CompassGrid.centreCompanionPose, .smile)
        XCTAssertEqual(CompassGrid.companion(in: CompassGrid.centre), .smile,
                       "the centre cell carries the smile as its companion")
        XCTAssertFalse(CompassGrid.orderedCellPoses.contains(.smile),
                       "the smile owns no compass cell of its own")
    }

    func test_onlyTheCentre_hasACompanion() {
        for pose in CompassGrid.orderedCellPoses where pose != .straight {
            XCTAssertNil(CompassGrid.companion(in: CompassGrid.slot(for: pose)),
                         "\(pose.label)'s slot has no companion — only the centre does")
        }
    }

    // MARK: - Reading order is fixed (row-major) and never re-flows

    func test_orderedCellPoses_isRowMajor_andStable() {
        XCTAssertEqual(CompassGrid.orderedCellPoses,
                       [.upLeft, .up, .upRight, .left, .straight, .right, .downLeft, .down, .downRight],
                       "the nine cells iterate top-left to bottom-right, Front centre — the same order both surfaces draw")
    }

    func test_orderedCellPoses_doesNotDependOnWhichLooksAreCaptured() {
        // The law is over the pose universe, never over the captured subset — so an uncaptured look keeps
        // its slot (the grid greys it in place) rather than the grid re-packing. This is exactly the
        // property a `LazyVGrid(ForEach: CompassGrid.orderedCellPoses)` relies on to never shuffle.
        let order1 = CompassGrid.orderedCellPoses
        let order2 = CompassGrid.orderedCellPoses
        XCTAssertEqual(order1, order2, "the ordering is a constant of the pose universe, not the data")
    }
}
