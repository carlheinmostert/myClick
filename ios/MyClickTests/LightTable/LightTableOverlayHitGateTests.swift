import XCTest
import UIKit
@testable import MyClick

final class LightTableOverlayHitGateTests: XCTestCase {

    func test_rest_allowsUnderlyingHits() {
        XCTAssertFalse(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: false,
                importPickerPresented: false,
                identityMenuPresented: false,
                blockingAlertPresented: false,
                externalModalPresented: false,
                windowModalPresented: false),
            "idle Light Table must keep strip / face taps live")
    }

    func test_importSourceDialog_blocksUnderlyingHits() {
        XCTAssertTrue(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: true,
                importPickerPresented: false,
                identityMenuPresented: false,
                blockingAlertPresented: false,
                externalModalPresented: false),
            "Import from confirmationDialog must silence strip face taps")
    }

    func test_importPickerSheet_blocksUnderlyingHits() {
        XCTAssertTrue(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: false,
                importPickerPresented: true,
                identityMenuPresented: false,
                blockingAlertPresented: false,
                externalModalPresented: false),
            "Photos/Files picker sheet must silence strip face taps")
    }

    func test_whoIsThisMenu_blocksUnderlyingHits() {
        XCTAssertTrue(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: false,
                importPickerPresented: false,
                identityMenuPresented: true,
                blockingAlertPresented: false,
                externalModalPresented: false),
            "Who is this? dialog must not stack a second face tap underneath")
    }

    func test_blockingAlert_blocksUnderlyingHits() {
        XCTAssertTrue(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: false,
                importPickerPresented: false,
                identityMenuPresented: false,
                blockingAlertPresented: true,
                externalModalPresented: false))
    }

    func test_externalHubOrSettings_blocksUnderlyingHits() {
        XCTAssertTrue(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: false,
                importPickerPresented: false,
                identityMenuPresented: false,
                blockingAlertPresented: false,
                externalModalPresented: true),
            "Hub / Settings sheets presented by the host must silence LT gestures")
    }

    func test_windowModalAlone_blocksUnderlyingHits() {
        XCTAssertTrue(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: false,
                importPickerPresented: false,
                identityMenuPresented: false,
                blockingAlertPresented: false,
                externalModalPresented: false,
                windowModalPresented: true),
            "UIKit presented VC (confirmationDialog/sheet) must silence LT even if SwiftUI flags lag")
    }

    func test_windowHasPresentedModal_nilWindow_isFalse() {
        XCTAssertFalse(LightTableOverlayHitGate.windowHasPresentedModal(nil))
    }

    func test_anySingleOverlayFlag_blocksUnderlyingHits() {
        let flags: [(String, (Bool, Bool, Bool, Bool, Bool, Bool))] = [
            ("importSource", (true, false, false, false, false, false)),
            ("importPicker", (false, true, false, false, false, false)),
            ("identity", (false, false, true, false, false, false)),
            ("alert", (false, false, false, true, false, false)),
            ("external", (false, false, false, false, true, false)),
            ("window", (false, false, false, false, false, true)),
        ]
        for (name, f) in flags {
            XCTAssertTrue(
                LightTableOverlayHitGate.blocksUnderlyingHits(
                    showingImportSource: f.0,
                    importPickerPresented: f.1,
                    identityMenuPresented: f.2,
                    blockingAlertPresented: f.3,
                    externalModalPresented: f.4,
                    windowModalPresented: f.5),
                "\(name) alone must block underlying LT hits")
        }
    }

    @MainActor
    func test_absoluteHitSink_claimsEntireBounds() {
        let sink = AbsoluteHitSinkView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let mid = CGPoint(x: 195, y: 422)
        let hit = sink.hitTest(mid, with: nil)
        XCTAssertTrue(hit === sink, "UIKit hit sink must claim centre taps — not pass through")

        let corner = CGPoint(x: 10, y: 10)
        XCTAssertTrue(sink.hitTest(corner, with: nil) === sink)

        let outside = CGPoint(x: 400, y: 10)
        XCTAssertNil(sink.hitTest(outside, with: nil), "outside bounds must not claim")
    }

    @MainActor
    func test_absoluteHitSink_disabledWhenInteractionOff() {
        let sink = AbsoluteHitSinkView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        sink.isUserInteractionEnabled = false
        XCTAssertNil(sink.hitTest(CGPoint(x: 50, y: 50), with: nil))
    }
}
