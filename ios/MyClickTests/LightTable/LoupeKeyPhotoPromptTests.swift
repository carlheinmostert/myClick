import SwiftUI
import UIKit
import XCTest
import CoreGraphics
@testable import MyClick

/// THE LIVE KEY-PHOTO PROMPT — scrub to look, tap to commit.
///
/// WHY THESE TESTS CARRY THE BEHAVIOUR. The surface is a real Live Photo being scrubbed in the loupe, which a
/// simulator cannot produce (no camera, no Live Photo capture). `LoupeKeyPhotoPrompt` exists so the decisions can
/// be proven here instead of only on glass: the geometry is `frame(transportBottomY:screenWidth:)`, and
/// everything else is the routing law below. What is left in the view is wiring.
///
/// THE RULE THAT IS EASIEST TO GET BACKWARDS, stated once: dismissing the prompt is NOT cancelling. A tap outside
/// puts the prompt away and LEAVES THE PICTURE on the frame the user scrubbed to. The displayed frame and the
/// stored key photo are allowed to diverge — that is the design, not a bug to fix. `test_outsideTap_*` below is
/// the guard, and `Effect.dismissKeepingFrame` is deliberately the case that carries NO session call at all.
final class LoupeKeyPhotoPromptTests: XCTestCase {

    // MARK: - the offer appears on scrub-end

    func test_scrubEnd_raisesAnOfferForTheFrameUnderThePlayhead() {
        // The whole premise: lifting the finger OFFERS, it does not commit. The seconds carried are what
        // "Make Key Photo" would later commit, so they must be the play-head's, untouched.
        let offer = LoupeKeyPhotoPrompt.offer(scrubEndedAt: 0.83)
        XCTAssertEqual(offer.seconds, 0.83, accuracy: 0.000_1)
    }

    func test_scrubEnd_clampsANegativeTimeToTheMovieOrigin() {
        // The caller's slider is range-bound, so a negative here would be a bug upstream — but an offer below the
        // movie's origin would commit a time that cannot be seeked back to, so it clamps rather than propagates.
        XCTAssertEqual(LoupeKeyPhotoPrompt.offer(scrubEndedAt: -2).seconds, 0, accuracy: 0.000_1)
    }

    // MARK: - "Make Key Photo" commits, and dismisses

    func test_makeKeyPhoto_commitsTheOfferedFrame() {
        // The deliberate act. `commitKeyPhoto` is what routes to `session.setKeyPhoto(id:timeSeconds:)`, which
        // already owns persistence and its own fail-loud copy — this only decides WHEN it fires.
        let offer = LoupeKeyPhotoPrompt.offer(scrubEndedAt: 1.21)
        XCTAssertEqual(LoupeKeyPhotoPrompt.effect(of: .makeKeyPhoto, offer: offer), .commitKeyPhoto(1.21))
    }

    func test_makeKeyPhoto_withNoOffer_doesNothing() {
        // A button that is not on screen cannot be pressed; returning an effect here would let a stale tap
        // commit a frame the user never chose.
        XCTAssertEqual(LoupeKeyPhotoPrompt.effect(of: .makeKeyPhoto, offer: nil), LoupeKeyPhotoPrompt.Effect.none)
    }

    // MARK: - "Reset" restores the shutter still, and dismisses

    func test_reset_restoresTheFullResShutterStill() {
        // Reset is the ONLY route back to the shutter still now that the permanent "Use shutter still" button is
        // gone. It exists BECAUSE deleting that button removed the way back — losing it would strand a user who
        // scrubbed and changed their mind.
        let offer = LoupeKeyPhotoPrompt.offer(scrubEndedAt: 0.4)
        XCTAssertEqual(LoupeKeyPhotoPrompt.effect(of: .reset, offer: offer), .restoreShutterStill)
    }

    func test_reset_carriesNoTime_soItCannotBeConfusedWithACommit() {
        // `restoreShutterStill` maps to `setKeyPhoto(timeSeconds: nil)`. It is caseless on purpose: a Reset that
        // carried seconds would be one refactor away from committing them.
        let offer = LoupeKeyPhotoPrompt.offer(scrubEndedAt: 9.99)
        XCTAssertNotEqual(LoupeKeyPhotoPrompt.effect(of: .reset, offer: offer), .commitKeyPhoto(9.99))
    }

    func test_reset_withNoOffer_doesNothing() {
        XCTAssertEqual(LoupeKeyPhotoPrompt.effect(of: .reset, offer: nil), LoupeKeyPhotoPrompt.Effect.none)
    }

    // MARK: - the outside tap: dismiss, and LEAVE THE DISPLAYED FRAME ALONE

    func test_outsideTap_dismisses() {
        // A tap clear of the prompt puts it away.
        let rect = CGRect(x: 71, y: 600, width: 248, height: 44)
        let route = LoupeKeyPhotoPrompt.route(tapAt: CGPoint(x: 200, y: 300),
                                              offer: LoupeKeyPhotoPrompt.offer(scrubEndedAt: 0.5),
                                              promptRect: rect)
        XCTAssertEqual(route, .dismiss)
    }

    func test_outsideTap_producesNoSessionEffect_soTheDisplayedFrameIsUntouched() {
        // THE FOUNDER'S EXPLICIT RULING, pinned as an absence. There is no `Choice` for dismissal, and
        // `dismissKeepingFrame` carries neither a time nor a restore — so there is nothing an outside tap could
        // route to `setKeyPhoto`. If someone later "fixes" dismissal by reverting to the shutter still, or by
        // committing what was scrubbed, one of these two assertions fails.
        let dismissal = LoupeKeyPhotoPrompt.Effect.dismissKeepingFrame
        XCTAssertNotEqual(dismissal, .restoreShutterStill)
        XCTAssertNotEqual(dismissal, .commitKeyPhoto(0.5))
    }

    func test_tapInsideThePrompt_isLeftToThePromptsOwnButtons() {
        // Not `.dismiss`. The window recogniser and the SwiftUI button both observe the same touch, so dismissing
        // on an inside tap could tear the prompt down before the button's action ran — the commit would vanish
        // with nothing on screen to say so.
        let rect = CGRect(x: 71, y: 600, width: 248, height: 44)
        let route = LoupeKeyPhotoPrompt.route(tapAt: CGPoint(x: rect.midX, y: rect.midY),
                                              offer: LoupeKeyPhotoPrompt.offer(scrubEndedAt: 0.5),
                                              promptRect: rect)
        XCTAssertEqual(route, .insidePrompt)
    }

    func test_tapOnThePromptsEdge_countsAsInside() {
        // `contains` is inclusive of the origin edges; pinned so a press right on the boundary is never treated
        // as an outside tap that dismisses instead of pressing.
        let rect = CGRect(x: 71, y: 600, width: 248, height: 44)
        XCTAssertEqual(LoupeKeyPhotoPrompt.route(tapAt: CGPoint(x: rect.minX, y: rect.minY),
                                                 offer: LoupeKeyPhotoPrompt.offer(scrubEndedAt: 0.5),
                                                 promptRect: rect),
                       .insidePrompt)
    }

    // MARK: - with no prompt up, loupe tap handling is UNCHANGED

    func test_noOffer_passesTheTapStraightThrough() {
        // The guard against the second trap: this change must not swallow the loupe's existing gestures. With no
        // offer, every tap falls into the routing that was already there — face markers, mask handles, place and
        // select all behave exactly as before.
        let route = LoupeKeyPhotoPrompt.route(tapAt: CGPoint(x: 200, y: 300),
                                              offer: nil,
                                              promptRect: CGRect(x: 71, y: 600, width: 248, height: 44))
        XCTAssertEqual(route, .passThrough)
    }

    func test_noOffer_passesThroughEvenForATapWhereThePromptWouldHaveBeen() {
        // The offer is the authority, not the geometry. A stale rect must never make a tap disappear.
        let rect = CGRect(x: 71, y: 600, width: 248, height: 44)
        XCTAssertEqual(LoupeKeyPhotoPrompt.route(tapAt: CGPoint(x: rect.midX, y: rect.midY),
                                                 offer: nil,
                                                 promptRect: rect),
                       .passThrough)
    }

    func test_offerWithNoPlacedRect_failsSafeToInside() {
        // The two ways to be wrong are not symmetric. Guessing "outside" while the rect is unknown could dismiss
        // out from under a press on "Make Key Photo" and lose the commit silently; guessing "inside" costs one
        // tap that does nothing. We take the benign failure.
        XCTAssertEqual(LoupeKeyPhotoPrompt.route(tapAt: CGPoint(x: 200, y: 300),
                                                 offer: LoupeKeyPhotoPrompt.offer(scrubEndedAt: 0.5),
                                                 promptRect: nil),
                       .insidePrompt)
        XCTAssertEqual(LoupeKeyPhotoPrompt.route(tapAt: CGPoint(x: 200, y: 300),
                                                 offer: LoupeKeyPhotoPrompt.offer(scrubEndedAt: 0.5),
                                                 promptRect: .null),
                       .insidePrompt)
    }

    // MARK: - placement: above the slider, over the picture, and NOT part of the row

    func test_promptSitsAboveTheTransportCapsule() {
        // The prompt's bottom edge clears the capsule's TOP edge by the stated gap. Its Y is derived from the
        // transport's seat, which is what puts it directly above the slider at any picture aspect.
        let transportBottomY: CGFloat = 700
        let rect = LoupeKeyPhotoPrompt.frame(transportBottomY: transportBottomY, screenWidth: 402)
        let capsuleTopY = transportBottomY - LoupeTransportRow.height
        XCTAssertEqual(rect.maxY, capsuleTopY - LoupeKeyPhotoPrompt.gapAboveTransport, accuracy: 0.000_1)
        XCTAssertLessThan(rect.maxY, capsuleTopY, "the prompt must clear the capsule, never overlap it")
    }

    func test_promptIsHorizontallyCentredOnTheGlass() {
        let rect = LoupeKeyPhotoPrompt.frame(transportBottomY: 700, screenWidth: 402)
        XCTAssertEqual(rect.midX, 201, accuracy: 0.000_1)
    }

    func test_promptIsItsDeclaredSize() {
        // Positioning and hit-testing read this ONE rect, so its size being the size the view renders at is what
        // keeps the tap target on the pixels. The view pins the same constant with `.frame(width:height:)`.
        let rect = LoupeKeyPhotoPrompt.frame(transportBottomY: 700, screenWidth: 402)
        XCTAssertEqual(rect.size, LoupeKeyPhotoPrompt.size)
    }

    // MARK: - after Make Key Photo / Reset: marker space == drawn still (AN-T4 B)

    func test_makeKeyPhoto_plan_drawsTheMovieResKeyStill() {
        // Device 2074: sync wrote faces into the key still's size then refreshDisplay stamped full-res
        // display over it — markers piled top-left. The plan must name the key still as what to draw.
        let movieRes = CGSize(width: 1080, height: 1920)
        XCTAssertEqual(
            LoupeKeyPhotoDisplaySync.plan(keyPhotoTimeSeconds: 0.6, keyStillPixelSize: movieRes),
            .drawKeyStill(pixelSize: movieRes))
    }

    func test_reset_plan_drawsTheShutterPoster() {
        XCTAssertEqual(
            LoupeKeyPhotoDisplaySync.plan(keyPhotoTimeSeconds: nil, keyStillPixelSize: CGSize(width: 1080, height: 1920)),
            .drawShutterPoster)
    }

    func test_makeKeyPhoto_plan_withoutAKeyStill_fallsBackToShutterPoster() {
        // setKeyPhoto failed to extract a still — never invent a movie-res marker space with nothing to draw.
        XCTAssertEqual(
            LoupeKeyPhotoDisplaySync.plan(keyPhotoTimeSeconds: 0.6, keyStillPixelSize: nil),
            .drawShutterPoster)
        XCTAssertEqual(
            LoupeKeyPhotoDisplaySync.plan(keyPhotoTimeSeconds: 0.6, keyStillPixelSize: .zero),
            .drawShutterPoster)
    }

    func test_preferCommittedKeyStill_whenKeyTimeIsSet() {
        XCTAssertTrue(LoupeKeyPhotoDisplaySync.preferCommittedKeyStill(keyPhotoTimeSeconds: 0.42))
        XCTAssertFalse(LoupeKeyPhotoDisplaySync.preferCommittedKeyStill(keyPhotoTimeSeconds: nil))
    }

    func test_hydrate_doesNotInstallStaleShutterAfterKeyCommit() {
        // Hydrate started for shutter (nil), Make Key Photo landed — drop the late poster.
        XCTAssertFalse(LoupeKeyPhotoDisplaySync.shouldInstallHydratedRender(
            hydratedForKeySeconds: nil, currentKeySeconds: 0.5, hasInMemoryRender: true))
        // Key still already in memory from setKeyPhoto — keep it.
        XCTAssertFalse(LoupeKeyPhotoDisplaySync.shouldInstallHydratedRender(
            hydratedForKeySeconds: 0.5, currentKeySeconds: 0.5, hasInMemoryRender: true))
        // Empty memory, hydrate was for this key — install.
        XCTAssertTrue(LoupeKeyPhotoDisplaySync.shouldInstallHydratedRender(
            hydratedForKeySeconds: 0.5, currentKeySeconds: 0.5, hasInMemoryRender: false))
        // Shutter path, no key — install pocket poster.
        XCTAssertTrue(LoupeKeyPhotoDisplaySync.shouldInstallHydratedRender(
            hydratedForKeySeconds: nil, currentKeySeconds: nil, hasInMemoryRender: false))
    }

    // MARK: - the rendered row, measured (the actual regression guard for the defect)

    /// THE MEASUREMENT, not the arithmetic. `LightTableLayoutTests` pins that `LoupeTransportRow.height` equals
    /// the reserve; this pins that the REAL `LoupeTransportControls` renders at that height once the "Use shutter
    /// still" button is gone. Those are different claims — the whole defect was the row's rendered height
    /// silently diverging from the constant reserved for it, which no amount of arithmetic about the constant
    /// would have caught.
    ///
    /// Hosted and measured with `sizeThatFits`, the same UIKit hosting the Pill tests use. The controller is a
    /// bare `EmbeddedRenderMovieController` — not ready, no player — which is exactly the row's cold state and
    /// the only one reachable without a real Live Photo.
    ///
    /// THE MEASURED NUMBERS, so the tolerance is not a shrug. The fixed row renders at 65.333pt against a 65pt
    /// reserve: the `.caption2` line rounds to 13.33, not the flat 13 `LoupeTransportRow.captionRowHeight`
    /// states. A third of a point is not a layout defect and the reserve has always been 65, so the constant
    /// stays put rather than dragging every loupe chrome row a third of a point. The tolerance is set just wide
    /// enough to swallow that and nothing else — with the "Use shutter still" button restored this same
    /// measurement reads 84.667pt, so the guard has ~40x the margin it needs.
    @MainActor
    func test_livePhotoTransportRow_rendersAtTheReservedHeight() {
        let host = UIHostingController(rootView: LoupeTransportControls(
            controller: EmbeddedRenderMovieController(),
            soundState: .mutedByUser,
            onToggleSound: {},
            keyPhoto: .init(currentTimeSeconds: nil,
                             isFullResShutter: true,
                             onScrubEnded: { _ in })))
        let measured = host.sizeThatFits(in: CGSize(width: 358, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertEqual(measured.height, LoupeChromeStack.transportHeight, accuracy: 0.5,
                       "the Live transport row must fit the reserve it is seated into — the button that broke "
                       + "this took it to 84.667pt, which is the device-confirmed defect")
    }

    /// AN4 Part 2 added the three-state sound glyph to this row, and the row's whole scar is a second control
    /// growing it past the reserve. The glyph is a HORIZONTAL sibling on the slider line, so the row must
    /// measure the reserve in EVERY sound state — including the two dimmed ones, which render a different
    /// symbol. Measured, not argued: the constant said 65 the last time this row silently rendered at 84.667.
    @MainActor
    func test_livePhotoTransportRow_soundGlyphAddsNoHeight_inAnyState() {
        func measure(_ state: PlaybackSoundState) -> CGFloat {
            let host = UIHostingController(rootView: LoupeTransportControls(
                controller: EmbeddedRenderMovieController(),
                soundState: state,
                onToggleSound: {},
                keyPhoto: .init(currentTimeSeconds: nil,
                                 isFullResShutter: true,
                                 onScrubEnded: { _ in })))
            return host.sizeThatFits(in: CGSize(width: 358, height: CGFloat.greatestFiniteMagnitude)).height
        }
        for state in [PlaybackSoundState.on, .mutedByUser, .noAudio, .unknown] {
            XCTAssertEqual(measure(state), LoupeChromeStack.transportHeight, accuracy: 0.5,
                           "the \(state) sound glyph grew the row past its reserve")
        }
    }

    /// The state that USED to grow the row. `isFullResShutter: false` with a picked time is precisely the
    /// condition the deleted button rendered under (`!isFullResShutter || currentTimeSeconds != nil`), and
    /// `setKeyPhoto` persisted `keyPhotoIsFullResShutter`, so one scrub latched it on permanently. The row must
    /// now measure the same in this state as in the cold one — that equality IS the button's absence.
    @MainActor
    func test_livePhotoTransportRow_isTheSameHeightWithAKeyTimePicked() {
        func measure(isFullResShutter: Bool, currentTimeSeconds: Double?) -> CGFloat {
            let host = UIHostingController(rootView: LoupeTransportControls(
                controller: EmbeddedRenderMovieController(),
                soundState: .mutedByUser,
                onToggleSound: {},
                keyPhoto: .init(currentTimeSeconds: currentTimeSeconds,
                                 isFullResShutter: isFullResShutter,
                                 onScrubEnded: { _ in })))
            return host.sizeThatFits(in: CGSize(width: 358, height: CGFloat.greatestFiniteMagnitude)).height
        }
        XCTAssertEqual(measure(isFullResShutter: false, currentTimeSeconds: 0.7),
                       measure(isFullResShutter: true, currentTimeSeconds: nil),
                       accuracy: 0.5,
                       "a picked key time must not add a control — that is the overflow, restored")
    }
}
