import XCTest
import CoreGraphics
@testable import MyClick

/// X38 — unit coverage for the load-bearing size-rejection that stops the
/// deviceScreenSize <-> overlay.frame feedback loop. iPhone 17 Pro portrait ~ 402 x 874.
final class DeviceGlassPolicyTests: XCTestCase {

    private let screen = CGSize(width: 402, height: 874)
    private let knownPortrait = CGSize(width: 402, height: 874)

    func test_rejectsCollapsedColumn() {
        // The ~265pt collapse that a co-mounted ring overlay squeezes the viewfinder into.
        let adopted = DeviceGlassPolicy.adopt(candidate: CGSize(width: 265, height: 570),
                                              known: knownPortrait,
                                              screen: screen)
        XCTAssertNil(adopted, "A ~265pt collapsed column must be rejected.")
    }

    func test_rejectsInflatedPhantom() {
        // The historical ~655pt inflated phantom.
        let adopted = DeviceGlassPolicy.adopt(candidate: CGSize(width: 655, height: 900),
                                              known: knownPortrait,
                                              screen: screen)
        XCTAssertNil(adopted, "A ~655pt inflated phantom must be rejected.")
    }

    func test_acceptsCleanPortrait() {
        let candidate = CGSize(width: 402, height: 874)
        let adopted = DeviceGlassPolicy.adopt(candidate: candidate,
                                              known: knownPortrait,
                                              screen: screen)
        XCTAssertEqual(adopted, candidate, "A clean full-screen portrait measurement must be adopted.")
    }

    func test_acceptsLandscapeRotation() {
        // The case the raw WIP wrongly rejected — a legitimate landscape rotation must PASS now.
        let candidate = CGSize(width: 874, height: 402)
        let adopted = DeviceGlassPolicy.adopt(candidate: candidate,
                                              known: knownPortrait,
                                              screen: screen)
        XCTAssertEqual(adopted, candidate, "A legitimate landscape rotation must be adopted.")
    }

    func test_firstLaunchNoKnownSize_acceptsCleanPortrait() {
        let candidate = CGSize(width: 402, height: 874)
        let adopted = DeviceGlassPolicy.adopt(candidate: candidate,
                                              known: .zero,
                                              screen: screen)
        XCTAssertEqual(adopted, candidate, "First launch (no known size) must adopt a clean portrait.")
    }

    func test_firstLaunchNoKnownSize_rejectsCollapsedColumn() {
        let adopted = DeviceGlassPolicy.adopt(candidate: CGSize(width: 265, height: 570),
                                              known: .zero,
                                              screen: screen)
        XCTAssertNil(adopted, "First launch (no known size) must still reject a ~265pt collapse.")
    }

    func test_rejectsDegenerateZeroCandidate() {
        let adopted = DeviceGlassPolicy.adopt(candidate: .zero,
                                              known: knownPortrait,
                                              screen: screen)
        XCTAssertNil(adopted, "A degenerate/zero candidate must be rejected.")
    }
}
