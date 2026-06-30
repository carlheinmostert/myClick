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

    // MARK: The four gating conditions (§2.6 — all four must hold; any drop pauses accrual)

    func test_gates_eligibleOnlyWhenAllFourHold() {
        XCTAssertTrue(ViewTimeGates(streamOnScreen: true, appActive: true,
                                    deviceUnlocked: true, deviceNotFlat: true).eligible)
    }

    func test_gates_anySingleDrop_pausesAccrual() {
        XCTAssertFalse(ViewTimeGates(streamOnScreen: false, appActive: true,
                                     deviceUnlocked: true, deviceNotFlat: true).eligible,
                       "leaving the Stream pauses accrual")
        XCTAssertFalse(ViewTimeGates(streamOnScreen: true, appActive: false,
                                     deviceUnlocked: true, deviceNotFlat: true).eligible,
                       "backgrounding the app pauses accrual")
        XCTAssertFalse(ViewTimeGates(streamOnScreen: true, appActive: true,
                                     deviceUnlocked: false, deviceNotFlat: true).eligible,
                       "locking the device pauses accrual")
        XCTAssertFalse(ViewTimeGates(streamOnScreen: true, appActive: true,
                                     deviceUnlocked: true, deviceNotFlat: false).eligible,
                       "laying the phone flat on a surface pauses accrual")
    }

    func test_gates_allDown_notEligible() {
        XCTAssertFalse(ViewTimeGates(streamOnScreen: false, appActive: false,
                                     deviceUnlocked: false, deviceNotFlat: false).eligible)
    }

    /// The fourth gate is ANDed in: with the other three up, the flat gate alone toggles eligibility, and it
    /// defaults permissive (`deviceNotFlat == true`) so a build that never sets it behaves like the old three.
    func test_gates_flatGate_isAndedIn_andDefaultsPermissive() {
        // The other three up + not flat → eligible.
        XCTAssertTrue(ViewTimeGates(streamOnScreen: true, appActive: true,
                                    deviceUnlocked: true, deviceNotFlat: true).eligible)
        // Same, but flat → NOT eligible (the flat gate is the only thing that changed).
        XCTAssertFalse(ViewTimeGates(streamOnScreen: true, appActive: true,
                                     deviceUnlocked: true, deviceNotFlat: false).eligible,
                       "flat ANDs out even with the other three up")
        // Omitting the flat field defaults it permissive (not-flat) → behaves like the legacy three-gate build.
        XCTAssertTrue(ViewTimeGates(streamOnScreen: true, appActive: true, deviceUnlocked: true).eligible,
                      "the flat gate defaults permissive so it never spuriously pauses without motion data")
    }

    // MARK: Item 7b — split a zoomed-out bucket's dwell across its member photos (blockShare / N)

    func test_splitBlockShare_dividesEvenlyAcrossMembers() {
        // A bucket BLOCK covering 4 photos with a 0.8 on-screen area share: each photo earns 0.8/4 = 0.2.
        let ids = (0..<4).map { _ in id() }
        let out = ViewTimeAccrual.splitBlockShare(blockShare: 0.8, members: ids)
        XCTAssertEqual(out.count, 4)
        for s in out { XCTAssertEqual(s.share, 0.2, accuracy: 1e-9, "blockShare/N == 0.8/4 == 0.2") }
        // The block's whole share is conserved across its members.
        XCTAssertEqual(out.reduce(0) { $0 + $1.share }, 0.8, accuracy: 1e-9)
    }

    func test_splitBlockShare_singleMember_getsFullCredit_feedLevelParity() {
        // At the Feed level a block is ONE photo (N == 1) — it must get the FULL block share, byte-identical
        // to the old per-row path (so feed-level accrual is unchanged).
        let a = id()
        let out = ViewTimeAccrual.splitBlockShare(blockShare: 0.95, members: [a])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.blobID, a)
        XCTAssertEqual(out.first?.share ?? 0, 0.95, accuracy: 1e-9, "N==1 ⇒ full credit (Feed parity)")
    }

    func test_splitBlockShare_emptyOrNonPositive_yieldsNothing() {
        XCTAssertTrue(ViewTimeAccrual.splitBlockShare(blockShare: 0.5, members: []).isEmpty)
        XCTAssertTrue(ViewTimeAccrual.splitBlockShare(blockShare: 0, members: [id()]).isEmpty)
        XCTAssertTrue(ViewTimeAccrual.splitBlockShare(blockShare: -0.3, members: [id()]).isEmpty)
    }

    func test_perPhotoShares_fromBlocks_flattensAndAccrues() {
        // Two on-screen blocks: a feed-style 1-member block (0.5) and a 5-photo bucket block (0.5). The
        // single photo earns 0.5; each of the 5 bucket photos earns 0.1. Feed through the accrual maths to
        // confirm the per-photo seconds match — this is what makes the heatmap glow when zoomed out.
        let solo = id()
        let bucket = (0..<5).map { _ in id() }
        let shares = ViewTimeAccrual.perPhotoShares(fromBlocks: [
            (share: 0.5, members: [solo]),
            (share: 0.5, members: bucket)
        ])
        let secs = ViewTimeAccrual.perPhotoSeconds(elapsed: 1.0, shares: shares)
        XCTAssertEqual(secs[solo] ?? 0, 0.5, accuracy: 1e-9, "the lone photo earns its whole block share")
        for b in bucket {
            XCTAssertEqual(secs[b] ?? 0, 0.1, accuracy: 1e-9, "each of 5 bucket photos earns 0.5/5 == 0.1")
        }
        // The whole on-screen second is conserved across everything visible.
        XCTAssertEqual(secs.values.reduce(0, +), 1.0, accuracy: 1e-9)
    }
}
