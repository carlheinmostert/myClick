import XCTest
@testable import MyClick

final class LightTableOverlayHitGateTests: XCTestCase {

    func test_rest_allowsUnderlyingHits() {
        XCTAssertFalse(
            LightTableOverlayHitGate.blocksUnderlyingHits(
                showingImportSource: false,
                importPickerPresented: false,
                identityMenuPresented: false,
                blockingAlertPresented: false,
                externalModalPresented: false),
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

    func test_windowHasPresentedModal_nilWindow_isFalse() {
        XCTAssertFalse(LightTableOverlayHitGate.windowHasPresentedModal(nil))
    }

    func test_anySingleOverlayFlag_blocksUnderlyingHits() {
        let flags: [(String, (Bool, Bool, Bool, Bool, Bool))] = [
            ("importSource", (true, false, false, false, false)),
            ("importPicker", (false, true, false, false, false)),
            ("identity", (false, false, true, false, false)),
            ("alert", (false, false, false, true, false)),
            ("external", (false, false, false, false, true)),
        ]
        for (name, f) in flags {
            XCTAssertTrue(
                LightTableOverlayHitGate.blocksUnderlyingHits(
                    showingImportSource: f.0,
                    importPickerPresented: f.1,
                    identityMenuPresented: f.2,
                    blockingAlertPresented: f.3,
                    externalModalPresented: f.4),
                "\(name) alone must block underlying LT hits")
        }
    }
}
