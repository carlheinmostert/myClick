// MyClickTests/LivePreviewContentTests.swift
import XCTest
import SwiftUI
import UIKit
@testable import MyClick

/// THE VIEWFINDER'S NO-CAMERA STATE — the regression gate for the bug where a denied camera showed a
/// perpetual spinner on black with no message and no route to Settings.
///
/// The old shape had two independent faults and fixing either alone would have left the screen broken:
///
///  1. The explanation lived in a MODAL ALERT. Transient over a permanent condition — dismiss it once and
///     the user was stranded on the spinner forever, with no way back to it.
///  2. `cameraAccessDenied` was a STICKY `Bool` that nothing but the alert's own buttons ever cleared.
///     `start()` did not reset it, so a denial recorded once outlived the grant that fixed it.
///
/// Fault 2 is the dangerous one, because it only bites AFTER the fix for fault 1: moving the message
/// inline over a state that never clears pins "camera access is off" over a live camera permanently.
/// `test_start_resetsCameraStateToStarting` is that guard and is the most load-bearing test in this file.
final class LivePreviewContentTests: XCTestCase {

    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }

    private let allStates: [CameraAccessState] = [.starting, .running, .denied, .noInput]

    // MARK: - Frame-first: the invariant the primary surface is built on

    /// THE CORE INVARIANT. A delivered frame beats EVERY camera state — including the two message states.
    /// Cross-producted over all four so this cannot rot into "all except the one someone adds next".
    ///
    /// This is a deliberate divergence from the enrolment viewport (`CaptureViewport.viewport`), which
    /// checks state first. The two failure modes are not symmetric on the app's primary surface: a stale
    /// message over a live camera is a black screen where the product is, while a stale frame under a
    /// correct state is a moment of lag. The pixel evidence outranks the bookkeeping.
    func test_frameAlwaysWins_whateverTheCameraStateSays() {
        for state in allStates {
            XCTAssertEqual(
                LivePreviewContent.resolve(hasFrame: true, cameraState: state), .frame,
                "a delivered frame must draw even when cameraState is \(state) — no state value, however "
                + "stale or wrong, may black out a working camera")
        }
    }

    /// The mirror of the above: with no frame, every state maps to its own content and they stay distinct.
    func test_withNoFrame_eachStateMapsToItsOwnContent() {
        XCTAssertEqual(LivePreviewContent.resolve(hasFrame: false, cameraState: .denied), .denied)
        XCTAssertEqual(LivePreviewContent.resolve(hasFrame: false, cameraState: .noInput), .unavailable)
        XCTAssertEqual(LivePreviewContent.resolve(hasFrame: false, cameraState: .starting), .spinner)
    }

    /// `.running` with no frame is the FAIL-CLOSED spinner, not a message. The camera is delivering; the
    /// processor simply has not produced a frame that is safe to show yet. Telling the user the camera is
    /// unavailable there would be a lie, and showing an unprocessed frame is the one thing this surface
    /// must never do — so the spinner is correct, and this pins it.
    func test_runningWithNoFrame_isTheFailClosedSpinner_notAMessage() {
        XCTAssertEqual(LivePreviewContent.resolve(hasFrame: false, cameraState: .running), .spinner)
    }

    // MARK: - Capture chrome gating (Carl's call: hide the shutter, keep the pill)

    /// The shutter + flip cluster is hidden exactly on the two message states. A shutter drawn over a
    /// message saying there is no camera promises something the app cannot do, and a tap can only fail.
    func test_captureChrome_hiddenOnlyWhenAMessageIsShowing() {
        XCTAssertFalse(LivePreviewContent.denied.showsCaptureChrome)
        XCTAssertFalse(LivePreviewContent.unavailable.showsCaptureChrome)
        XCTAssertTrue(LivePreviewContent.frame.showsCaptureChrome)
        XCTAssertTrue(LivePreviewContent.spinner.showsCaptureChrome,
                      "the spinner is a camera that is coming up, not a camera that is gone — the shutter "
                      + "must not blink out during a normal start")
    }

    /// A denied camera with a stale frame still present keeps its chrome, because it is still showing a
    /// frame. Chrome visibility and the message are two readings of ONE resolver, so they cannot disagree.
    func test_captureChrome_followsTheSameResolverAsTheMessage() {
        for state in allStates {
            let content = LivePreviewContent.resolve(hasFrame: true, cameraState: state)
            XCTAssertTrue(content.showsCaptureChrome,
                          "chrome must track what is actually drawn, not the raw state (\(state))")
        }
    }

    // MARK: - The sticky-Bool regression guard

    /// THE MOST IMPORTANT TEST HERE. `start()` must re-arm the camera state on every open.
    ///
    /// The predecessor `cameraAccessDenied` Bool was never cleared by `start()` — only by the alert's two
    /// buttons. Rendering the message inline over a flag with that lifetime would pin "camera access is
    /// off" over a working camera for the rest of the process: the user grants access in Settings, returns,
    /// the camera opens perfectly, and the message stays. This asserts the state is only ever as old as the
    /// current camera open.
    @MainActor
    func test_start_resetsCameraStateToStarting() {
        let model = ViewfinderModel(store: tempStore())
        model.cameraSession(model.camera, didFailInputWith: .permissionDenied)
        XCTAssertEqual(model.cameraState, .denied, "precondition: the denial was recorded")

        model.start()

        XCTAssertEqual(model.cameraState, .starting,
                       "start() must re-arm the state — without this the inline message outlives the "
                       + "denial that caused it and covers a working camera forever")
    }

    /// The same guard for `.noInput`: a camera that was busy on one open must not still be reported busy
    /// on the next one.
    @MainActor
    func test_start_resetsCameraStateFromNoInputToo() {
        let model = ViewfinderModel(store: tempStore())
        model.cameraSession(model.camera, didFailInputWith: .noInput)
        XCTAssertEqual(model.cameraState, .noInput)

        model.start()

        XCTAssertEqual(model.cameraState, .starting)
    }

    // MARK: - The input-failure delegate

    /// The two causes stay distinct all the way to the view: only `.permissionDenied` earns the
    /// Open-Settings button, because it is the only one the user can act on.
    @MainActor
    func test_inputFailure_mapsEachCauseToItsOwnState() {
        let denied = ViewfinderModel(store: tempStore())
        denied.cameraSession(denied.camera, didFailInputWith: .permissionDenied)
        XCTAssertEqual(denied.cameraState, .denied)

        let busy = ViewfinderModel(store: tempStore())
        busy.cameraSession(busy.camera, didFailInputWith: .noInput)
        XCTAssertEqual(busy.cameraState, .noInput)
    }

    /// A camera failure must NOT raise the "Capture failed" alert any more. That alert carries lost
    /// captures — a photo that didn't save, a recording that wouldn't start — and routing a persistent
    /// no-camera condition into it produced a dead-end the user could only dismiss.
    ///
    /// The inverse matters just as much and is why the alert was KEPT rather than deleted: `lastError` is
    /// still the channel for those lost-capture events, so this asserts the camera path stops writing to
    /// it, not that the channel is gone.
    @MainActor
    func test_inputFailure_doesNotRaiseTheCaptureFailedAlert() {
        let model = ViewfinderModel(store: tempStore())
        model.cameraSession(model.camera, didFailInputWith: .noInput)
        XCTAssertNil(model.lastError,
                     "a missing camera is a state of the surface, not a lost capture — it must not "
                     + "consume the alert channel that lost captures need")
    }

    /// Frame-first cuts both ways: `stop()` does not clear `displayImage`, so a camera lost MID-SESSION
    /// (access revoked in Settings, another app seizing it, a runtime error) would freeze its last good
    /// frame on screen with the message unreachable behind it. The input-failure delegate is the one
    /// authoritative "there is no input" signal, so it drops the frame — which is what makes the denied
    /// message reachable at all after any successful camera session.
    @MainActor
    func test_inputFailure_dropsTheStaleFrameSoTheMessageIsReachable() {
        let model = ViewfinderModel(store: tempStore())
        model.livePreview.publishFrame(Self.solidImage(), camState: "test")
        XCTAssertNotNil(model.livePreview.displayImage, "precondition: a frame is on screen")

        model.cameraSession(model.camera, didFailInputWith: .permissionDenied)

        XCTAssertNil(model.livePreview.displayImage,
                     "the frozen last frame must go, or frame-first hides the message behind it")
        XCTAssertEqual(
            LivePreviewContent.resolve(hasFrame: model.livePreview.displayImage != nil,
                                       cameraState: model.cameraState),
            .denied)
    }

    /// Face markers go with the frame. A white outline naming someone, floating over a still that is no
    /// longer live, is the most misleading thing this surface could draw.
    @MainActor
    func test_inputFailure_dropsTheRecognisedFaceMarkersWithTheFrame() {
        let model = ViewfinderModel(store: tempStore())
        model.livePreview.publishFrame(Self.solidImage(), camState: "test")
        model.livePreview.publishRecognisedFaces(
            [RecognisedFace(rect: CGRect(x: 0, y: 0, width: 10, height: 10), name: "Ada")])
        XCTAssertFalse(model.livePreview.recognisedFaces.isEmpty)

        model.cameraSession(model.camera, didFailInputWith: .noInput)

        XCTAssertTrue(model.livePreview.recognisedFaces.isEmpty)
    }

    // MARK: - The copy itself

    // Asserted against `CameraMessage` rather than against a rendered view. SwiftUI draws `Text` into a
    // display layer instead of into inspectable subviews, so scraping a hosted `LivePreviewLayer` for its
    // strings returns nothing — an earlier draft of these tests did exactly that and "passed" while
    // proving nothing. Hoisting the copy into `CameraMessage` makes the exact words a user reads
    // assertable, and `LivePreviewLayer` is then a thin binding: it switches on the same state and lays
    // out whatever `CameraMessage` holds, with no strings of its own.

    /// Denied gets the button; unavailable does not. This is the entire structural difference between the
    /// two messages, and it is the one a user feels.
    func test_onlyTheDeniedMessageOffersOpenSettings() {
        XCTAssertTrue(CameraMessage.denied.opensSettings,
                      "denied is the one no-camera state the user can act on")
        XCTAssertFalse(CameraMessage.unavailable.opensSettings,
                       "there is nothing in Settings to fix here — offering the button would be a lie")
    }

    /// Each content state is paired with the right message, and the two non-message states have none.
    func test_eachContentCarriesItsOwnMessage() {
        XCTAssertEqual(LivePreviewContent.denied.message, .denied)
        XCTAssertEqual(LivePreviewContent.unavailable.message, .unavailable)
        XCTAssertNil(LivePreviewContent.frame.message)
        XCTAssertNil(LivePreviewContent.spinner.message,
                     "a camera still coming up has nothing to say — it shows a spinner, not a message")
    }

    /// The `.noInput` copy must not tell the user to check Settings. The old string did, and it was wrong
    /// BY CONSTRUCTION: `CameraSession.currentInputFailureReason()` returns `.noInput` only when the
    /// authorization status is NOT denied or restricted, so the one thing that message advised was
    /// guaranteed to be irrelevant every time it appeared. Denied is the state that talks about Settings.
    func test_unavailableCopyDoesNotSendTheUserToSettings() {
        XCTAssertFalse(CameraMessage.unavailable.body.contains("Settings"),
                       "`.noInput` is returned ONLY when permission is fine — Settings advice is wrong "
                       + "by construction here")
        XCTAssertTrue(CameraMessage.denied.body.contains("Settings"),
                      "denied is where the Settings route belongs")
    }

    /// The reassurance clause. On a product whose entire promise is custody of photos, a warning triangle
    /// with no word about existing photos invites exactly the wrong inference. Pinned so a future copy
    /// edit cannot quietly drop it.
    func test_unavailableCopyReassuresAboutPhotosAlreadyTaken() {
        XCTAssertTrue(CameraMessage.unavailable.body.contains("nothing you've already taken is affected"),
                      "load-bearing copy on a privacy product, not filler")
    }

    /// Both messages carry a headline, a body, and an icon — no half-built state that renders as a bare
    /// glyph over black, which is the failure this whole change exists to remove.
    func test_bothMessagesAreComplete() {
        for message in [CameraMessage.denied, .unavailable] {
            XCTAssertFalse(message.headline.isEmpty)
            XCTAssertFalse(message.body.isEmpty)
            XCTAssertFalse(message.icon.isEmpty)
            XCTAssertFalse(message.accessibilityIdentifier.isEmpty)
        }
        XCTAssertNotEqual(CameraMessage.denied.headline, CameraMessage.unavailable.headline,
                          "the two causes must read differently — that is the point of splitting them")
    }

    // MARK: - The rendered layer

    /// The message states actually PAINT. This is the assertion the whole change turns on: the bug being
    /// fixed was a screen that drew nothing a user could read, so "something was rendered" is precisely
    /// the property worth pinning — and it is one SwiftUI cannot hide from us the way it hides its `Text`
    /// views. The layer is rasterised over the same black backdrop production puts behind it, and the
    /// result must contain more than one distinct pixel value.
    ///
    /// Each rendered PNG is attached to the result bundle, so the states can be eyeballed after a run.
    @MainActor
    func test_messageStatesPaintSomethingLegible() {
        for (state, name) in [(CameraAccessState.denied, "denied"), (.noInput, "unavailable")] {
            guard let image = Self.render(cameraState: state) else {
                return XCTFail("ImageRenderer produced nothing for \(name)")
            }
            attach(image, named: "camera-\(name)")
            XCTAssertTrue(Self.isNonBlank(image),
                          "the \(name) state rendered a uniform (blank) frame — a message nobody can "
                          + "read is the bug this change exists to fix")
        }
    }

    /// The control for the test above: with no frame AND no failure, the layer paints the fail-closed
    /// spinner over black — visually quiet, and emphatically not a message.
    @MainActor
    func test_spinnerStatePaintsWithoutAMessage() {
        if let image = Self.render(cameraState: .starting) { attach(image, named: "camera-starting") }
        XCTAssertNil(LivePreviewContent.resolve(hasFrame: false, cameraState: .starting).message)
    }

    // MARK: - Helpers

    /// Host the real `LivePreviewLayer` at a phone size, in a real window, and force a layout pass. The
    /// window is not optional — a `UIHostingController` whose view never reaches one lays out nothing.
    /// Same window-backed hosting `FloatingToolPillHitTests` uses. Returned alongside the host purely to
    /// keep it alive for the caller's assertions.
    /// Rasterise the real `LivePreviewLayer` at a phone size.
    ///
    /// `ImageRenderer` rather than a hosted `UIWindow`: a window that belongs to no connected scene never
    /// commits its display list, so `drawHierarchy` comes back uniformly blank and every assertion over it
    /// is meaningless. `ImageRenderer` renders the view tree directly, with no window and no scene.
    ///
    /// Black goes behind the layer because that is what production puts there — `ViewfinderView.body`'s
    /// back layer is `Color.black.ignoresSafeArea()` and `LivePreviewLayer` itself is transparent. Without
    /// it this would render white-on-nothing and say nothing about what a user actually sees.
    @MainActor
    private static func render(cameraState: CameraAccessState,
                               store: LivePreviewStore = LivePreviewStore()) -> UIImage? {
        let renderer = ImageRenderer(content:
            ZStack {
                Color.black
                LivePreviewLayer(store: store, cameraState: cameraState)
            }
            .frame(width: 390, height: 844))
        renderer.scale = 2
        return renderer.uiImage
    }

    /// True when the image contains more than one distinct pixel value — i.e. something was actually
    /// drawn, rather than a uniform fill. Samples on a coarse grid; the messages cover a large central
    /// band, so a sparse sample is ample and keeps the test fast.
    @MainActor
    private static func isNonBlank(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(data: &pixels, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var seen = Set<UInt32>()
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                let i = (y * width + x) * 4
                seen.insert(UInt32(pixels[i]) << 16 | UInt32(pixels[i + 1]) << 8 | UInt32(pixels[i + 2]))
                if seen.count > 1 { return true }
            }
        }
        return false
    }

    /// Put a rendered state into the result bundle so it can be looked at after a run
    /// (`xcrun xcresulttool export attachments`). Purely a looking-at-it aid; no assertion depends on it.
    private func attach(_ image: UIImage, named name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A tiny opaque `CGImage` standing in for a delivered preview frame. Content is irrelevant — every
    /// assertion here turns on whether a frame EXISTS, never on what is in it.
    private static func solidImage(width: Int = 8, height: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}
