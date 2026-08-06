import XCTest
import SwiftUI
@testable import MyClick

@MainActor
final class RemovalFlowControllerTests: XCTestCase {

    // MARK: - CENTRE-SCREEN confirm frame (spec i) — the KEY regression: it MUST land centred on screen

    /// A range of realistic screen sizes + safe-area insets, including iPhone 17 Pro-class dimensions. For every
    /// one the confirm card must be HORIZONTALLY CENTRED and fully WITHIN the visible safe-area rect — the maths,
    /// not an alignment guess, is what places it (the camera-less sim can't show the live overlay).
    private let screens: [(name: String, size: CGSize, safe: EdgeInsets)] = [
        ("iPhone 17 Pro portrait", CGSize(width: 402, height: 874),
         EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)),
        ("iPhone 17 Pro landscape", CGSize(width: 874, height: 402),
         EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)),
        ("small phone", CGSize(width: 320, height: 568),
         EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)),
        ("large phone", CGSize(width: 440, height: 956),
         EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)),
    ]

    func testConfirmFrameIsHorizontallyCentred() {
        let card = CGSize(width: 320, height: 150)
        for s in screens {
            let cardW = min(card.width, s.size.width - 48)
            let frame = RemovalFlowController.confirmFrame(
                cardSize: CGSize(width: cardW, height: card.height), container: s.size, safeArea: s.safe)
            // Symmetric horizontal insets (or none) => the card is EXACTLY horizontally centred on screen.
            XCTAssertEqual(frame.midX, s.size.width / 2, accuracy: 0.5, "\(s.name): confirm card must be centred X")
        }
    }

    func testConfirmFrameStaysWithinVisibleSafeArea() {
        let card = CGSize(width: 320, height: 150)
        for s in screens {
            let cardW = min(card.width, s.size.width - 48)
            let frame = RemovalFlowController.confirmFrame(
                cardSize: CGSize(width: cardW, height: card.height), container: s.size, safeArea: s.safe)
            let visible = CGRect(x: s.safe.leading, y: s.safe.top,
                                 width: s.size.width - s.safe.leading - s.safe.trailing,
                                 height: s.size.height - s.safe.top - s.safe.bottom)
            XCTAssertGreaterThanOrEqual(frame.minX, visible.minX - 0.5, "\(s.name): left edge inside safe area")
            XCTAssertLessThanOrEqual(frame.maxX, visible.maxX + 0.5, "\(s.name): right edge inside safe area")
            XCTAssertGreaterThanOrEqual(frame.minY, visible.minY - 0.5, "\(s.name): top edge inside safe area")
            XCTAssertLessThanOrEqual(frame.maxY, visible.maxY + 0.5, "\(s.name): bottom edge inside safe area")
            // Explicitly NOT off-screen bottom-left (the exact device regression): the card centre is well inside.
            XCTAssertGreaterThan(frame.midX, s.size.width * 0.25, "\(s.name): not pushed to the left")
            XCTAssertLessThan(frame.midY, s.size.height * 0.85, "\(s.name): not pushed off the bottom")
        }
    }

    func testConfirmFrameVerticallyCentredWhenInsetsAllow() {
        // With comfortable room the card centres vertically too (mid of the container), not jammed to an edge.
        let container = CGSize(width: 402, height: 874)
        let safe = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let frame = RemovalFlowController.confirmFrame(
            cardSize: CGSize(width: 320, height: 150), container: container, safeArea: safe)
        XCTAssertEqual(frame.midY, container.height / 2, accuracy: 1, "confirm card centred Y when insets allow")
    }

    // MARK: - processing flag (item 2)

    func testWithRemovingFlipsProcessingFlagOnThenOff() async {
        let sut = RemovalFlowController()
        XCTAssertFalse(sut.isRemoving, "idle: not removing")
        var sawTrueDuringOp = false
        let result: Int = await sut.withRemoving {
            sawTrueDuringOp = sut.isRemoving   // the flag is HELD for the whole operation (incl. after yield)
            return 7
        }
        XCTAssertTrue(sawTrueDuringOp, "isRemoving is true while the erase runs")
        XCTAssertFalse(sut.isRemoving, "isRemoving clears once the erase finishes")
        XCTAssertEqual(result, 7, "the operation's result is returned")
    }

    func testWithRemovingClearsFlagEvenOnEarlyReturn() async {
        // The flag must never get stuck on — a defer clears it whatever the operation does (here it returns a
        // refusal-like false without touching the flag itself).
        let sut = RemovalFlowController()
        await sut.withRemoving { /* a no-op erase that "refuses" */ }
        XCTAssertFalse(sut.isRemoving, "the processing flag is cleared even when the erase did nothing")
    }

    func testWithRemovingHoldsFlagAcrossYieldSoSpinnerCanPaint() async {
        // Build 1568 F2: withRemoving yields once after setting the flag so SwiftUI can mount the spinner
        // before the heavy erase. Prove the flag is true at the start of the operation body (post-yield).
        let sut = RemovalFlowController()
        var flagAtOpStart = false
        await sut.withRemoving {
            flagAtOpStart = sut.isRemoving
            // Simulate a short async erase (the real path awaits rerenderOffMain).
            try? await Task.sleep(nanoseconds: 10_000_000)
            XCTAssertTrue(sut.isRemoving, "flag stays true across the async erase span")
        }
        XCTAssertTrue(flagAtOpStart, "flag is true when the erase body starts (after the paint yield)")
        XCTAssertFalse(sut.isRemoving)
    }
}
