import XCTest
@testable import MyClick

/// Slice B — the pure area-weighted ViewTime accrual math (ADR-0022 §2.6) and the three gating conditions.
/// No clock, no SwiftUI, no store: these exercise `ViewTimeAccrual.perPhotoSeconds` and `ViewTimeGates`.
final class ViewTimeAccrualTests: XCTestCase {

    private func id() -> BlobID { UUID() }

    // MARK: Area weighting (§2.6 — split the eligible second across photos by area share)

    func test_fullScreenPhoto_earnsTheWholeSecond() {
        let a = id()
        let out = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: [ViewTimeAreaShare(blobID: a, share: 1.0)])
        XCTAssertEqual(out[a] ?? 0, 1.0, accuracy: 1e-9, "a full-screen photo earns the full second")
    }

    func test_sevenTiledPhotos_eachEarnsRoughlyOneSeventh() {
        let ids = (0..<7).map { _ in id() }
        let shares = ids.map { ViewTimeAreaShare(blobID: $0, share: 1.0 / 7.0) }
        let out = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: shares)
        for i in ids {
            XCTAssertEqual(out[i] ?? 0, 1.0 / 7.0, accuracy: 1e-9, "one of seven tiled earns ~1/7 of the second")
        }
        // The whole second is conserved across the seven.
        let total = out.values.reduce(0, +)
        XCTAssertEqual(total, 1.0, accuracy: 1e-9)
    }

    func test_halfScrolledPhoto_earnsByVisibleArea() {
        let a = id()
        // A photo half scrolled into view covers ~half the screen area => earns half the second.
        let out = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: [ViewTimeAreaShare(blobID: a, share: 0.5)])
        XCTAssertEqual(out[a] ?? 0, 0.5, accuracy: 1e-9, "a half-visible photo earns by its visible area")
    }

    func test_elapsedScalesLinearly() {
        let a = id()
        // 1 Hz is ample but a coalesced 2.5s tick should accrue 2.5x the area share.
        let out = ViewTimeAccrual.perPhotoSeconds(elapsed: 2.5, shares: [ViewTimeAreaShare(blobID: a, share: 0.4)])
        XCTAssertEqual(out[a] ?? 0, 1.0, accuracy: 1e-9, "0.4 share over 2.5s => 1.0s")
    }

    func test_smallPhotoMustStayLongerForSameViewTime() {
        // The intuitive consequence (§2.6): a small photo needs longer to match a large one's ViewTime.
        let big = id(), small = id()
        let bigOut = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: [ViewTimeAreaShare(blobID: big, share: 1.0)])
        // The small photo (0.25 share) needs 4 seconds to match the big photo's 1 second.
        let smallOut = ViewTimeAccrual.perPhotoSeconds(elapsed: 4.0, shares: [ViewTimeAreaShare(blobID: small, share: 0.25)])
        XCTAssertEqual(bigOut[big] ?? 0, smallOut[small] ?? 0, accuracy: 1e-9)
    }

    func test_nonPositiveElapsed_accruesNothing() {
        let a = id()
        XCTAssertTrue(ViewTimeAccrual.perPhotoSeconds(elapsed: 0, shares: [ViewTimeAreaShare(blobID: a, share: 1)]).isEmpty)
        XCTAssertTrue(ViewTimeAccrual.perPhotoSeconds(elapsed: -1, shares: [ViewTimeAreaShare(blobID: a, share: 1)]).isEmpty)
    }

    func test_emptyShares_accrueNothing() {
        XCTAssertTrue(ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: []).isEmpty)
    }

    func test_shareIsClampedToOne_oneSecondCap() {
        // A defensive over-1.0 share must not let a single photo earn more than the elapsed second.
        let a = id()
        let out = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: [ViewTimeAreaShare(blobID: a, share: 1.7)])
        XCTAssertEqual(out[a] ?? 0, 1.0, accuracy: 1e-9, "share clamps to 1.0 — never more than the second")
    }

    func test_negativeShare_isDropped() {
        let a = id()
        let out = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: [ViewTimeAreaShare(blobID: a, share: -0.3)])
        XCTAssertNil(out[a], "a negative share contributes nothing")
    }

    // MARK: The three gating conditions (§2.6 — all three must hold; any drop pauses accrual)

    func test_gates_eligibleOnlyWhenAllThreeHold() {
        XCTAssertTrue(ViewTimeGates(streamOnScreen: true, appActive: true, deviceUnlocked: true).eligible)
    }

    func test_gates_anySingleDrop_pausesAccrual() {
        XCTAssertFalse(ViewTimeGates(streamOnScreen: false, appActive: true, deviceUnlocked: true).eligible,
                       "leaving the Stream pauses accrual")
        XCTAssertFalse(ViewTimeGates(streamOnScreen: true, appActive: false, deviceUnlocked: true).eligible,
                       "backgrounding the app pauses accrual")
        XCTAssertFalse(ViewTimeGates(streamOnScreen: true, appActive: true, deviceUnlocked: false).eligible,
                       "locking the device pauses accrual")
    }

    func test_gates_allDown_notEligible() {
        XCTAssertFalse(ViewTimeGates(streamOnScreen: false, appActive: false, deviceUnlocked: false).eligible)
    }
}
