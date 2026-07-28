import XCTest
import CoreGraphics
@testable import MyClick

/// TWO LIGHT TABLE TOOLS ARE STILLS-ONLY: person removal (founder decision 2026-07-26) and manual blur
/// (2026-07-27). Both were shown to leak on motion media before they were gated.
///
/// PERSON REMOVAL. The research scoped v1 to single photos, but nothing enforced it: an erase rewrites a Live
/// Photo's still half only, `VideoRenderWorker` has no removal path, and develop then publishes the erased still
/// PAIRED with the untreated render movie — gone at rest, present on play — while `ProvenanceStamp.from(record:)`
/// counts the removal over that pair and asserts a treatment the delivered motion does not carry.
///
/// MANUAL BLUR is worse, because of what it IS: the fallback for a person the DETECTOR MISSED. Missed on the
/// still means missed by Pass 1, means no track on the movie, so a hand-placed mask that only reaches
/// `renderBlob` leaves that person UNOBSCURED AND FULLY VISIBLE in the published movie — while the stamp counts
/// the mask. On a plain video the tool refused only by ACCIDENT (`decryptOriginal` throws on a phantom
/// `originalBlob`), with a message that blamed the photo instead of naming the rule.
///
/// `StillOnlyEditAvailability` is the one predicate every surface consults (the toolbar's Remove branch and Face
/// blur toggle, the filmstrip's centre-plate brush and single-tap placement, the loupe's removal overlay and
/// marker edits), so the rule cannot drift between surfaces OR between the two tools. It is pure, which is why
/// the whole media matrix is proven here — the Light Table is not simulator-renderable.
final class StillOnlyEditAvailabilityTests: XCTestCase {

    // MARK: - the raw predicate, one case per media kind

    func test_still_isTheOnlyAvailableKind() {
        XCTAssertEqual(
            StillOnlyEditAvailability.verdict(isVideo: false, isLivePhoto: false, isRendering: false),
            .available)
        XCTAssertTrue(
            StillOnlyEditAvailability.allows(isVideo: false, isLivePhoto: false, isRendering: false))
    }

    func test_livePhoto_isRefused() {
        // The pocket sets BOTH flags for a Live Photo; this is the shape production actually produces.
        XCTAssertEqual(
            StillOnlyEditAvailability.verdict(isVideo: true, isLivePhoto: true, isRendering: false),
            .livePhoto)
        XCTAssertFalse(
            StillOnlyEditAvailability.allows(isVideo: true, isLivePhoto: true, isRendering: false))
    }

    func test_plainVideo_isRefused() {
        XCTAssertEqual(
            StillOnlyEditAvailability.verdict(isVideo: true, isLivePhoto: false, isRendering: false),
            .video)
        XCTAssertFalse(
            StillOnlyEditAvailability.allows(isVideo: true, isLivePhoto: false, isRendering: false))
    }

    func test_stillRendering_isRefused() {
        // No reviewable render exists yet, so there is nothing to erase or blur against. Fail closed.
        XCTAssertEqual(
            StillOnlyEditAvailability.verdict(isVideo: false, isLivePhoto: false, isRendering: true),
            .rendering)
        XCTAssertFalse(
            StillOnlyEditAvailability.allows(isVideo: false, isLivePhoto: false, isRendering: true))
    }

    func test_livePhotoWins_overRenderingAndPlainVideo() {
        // ORDERING IS A COPY DECISION, not an accident. A still-rendering Live Photo must NOT be told "still
        // finishing" (which promises the tool opens later) — its refusal is permanent, so the durable media
        // reason wins over the transient one.
        XCTAssertEqual(
            StillOnlyEditAvailability.verdict(isVideo: true, isLivePhoto: true, isRendering: true),
            .livePhoto)
        // And a rendering plain video reads as a video, not as "still finishing".
        XCTAssertEqual(
            StillOnlyEditAvailability.verdict(isVideo: true, isLivePhoto: false, isRendering: true),
            .video)
    }

    func test_livePhotoFlagAloneIsEnough() {
        // The gate must not depend on callers also setting `isVideo` — trust the Live Photo flag on its own.
        XCTAssertEqual(
            StillOnlyEditAvailability.verdict(isVideo: false, isLivePhoto: true, isRendering: false),
            .livePhoto)
    }

    // MARK: - one verdict, two tools: the media answer never differs, only the sentence

    func test_theVerdictIsIdenticalForBothLeakTools() {
        // THE WHOLE POINT of one predicate. The removal leak and the blur leak have the same shape (an edit
        // rewrites `renderBlob` and never `renderVideoBlob`), so a media kind that refuses one must refuse the
        // other. If these ever diverge, the loupe and the strip will diverge next.
        for frame in [Self.frame(), Self.frame(isVideo: true, isLivePhoto: true),
                      Self.frame(isVideo: true), Self.frame(state: .rendering)] {
            let verdict = StillOnlyEditAvailability.verdict(for: frame)
            XCTAssertEqual(verdict.refusalHint(for: .personRemoval) == nil,
                           verdict.refusalHint(for: .manualBlur) == nil,
                           "the two leak tools disagreed about whether \(verdict) is refusable")
        }
    }

    // MARK: - Focus: the ONE deliberate divergence (founder decision 2026-07-28, "video only")

    func test_focusAcceptsALivePhoto_whileTheLeakToolsRefuseIt() {
        // The one media kind the three tools are ALLOWED to disagree about, and the reason availability is asked
        // per-TOOL. A Live Photo has a real `originalBlob`, so Focus renders its still half exactly as always;
        // refusing it would delete a capability that works. The leak tools still refuse it — their edit would
        // publish a still and a movie that disagree.
        let live = StillOnlyEditAvailability.verdict(for: Self.frame(isVideo: true, isLivePhoto: true))
        XCTAssertEqual(live, .livePhoto)
        XCTAssertTrue(live.isAvailable(for: .focus))
        XCTAssertFalse(live.isAvailable(for: .personRemoval))
        XCTAssertFalse(live.isAvailable(for: .manualBlur))
        // Not refused means nothing to explain, and no compact status to crowd the tile.
        XCTAssertNil(live.refusalHint(for: .focus))
        XCTAssertNil(live.statusWord(for: .focus))
    }

    func test_focusRefusesPlainVideo_andSaysWhyWithoutNamingLivePhotos() {
        // Focus is refused on a video for a REACHABILITY reason, not a leak: there is no still `original` to
        // render against. Its sentence must not name Live Photos — it still works on those, and copy the gate
        // itself contradicts is worse than no copy.
        let expected = "Photos only for now — Focus needs a still picture to work on, and a video hasn't got one."
        XCTAssertEqual(StillOnlyEditAvailability.Tool.focus.motionRefusalHint, expected)
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.video.refusalHint(for: .focus), expected)
        XCTAssertFalse(StillOnlyEditAvailability.Verdict.video.isAvailable(for: .focus))
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.video.statusWord(for: .focus), "Photos only")
        XCTAssertFalse(expected.lowercased().contains("live photo"),
                       "Focus refuses video only — its copy must not claim Live Photos are refused")
        // Its own sentences, never borrowed from a tool that means something else.
        XCTAssertNotEqual(StillOnlyEditAvailability.Tool.focus.motionRefusalHint,
                          StillOnlyEditAvailability.Tool.personRemoval.motionRefusalHint)
        XCTAssertNotEqual(StillOnlyEditAvailability.Tool.focus.motionRefusalHint,
                          StillOnlyEditAvailability.Tool.manualBlur.motionRefusalHint)
    }

    func test_focusStillFailsClosedOnRenderingAndNoPhoto() {
        // Narrower on Live Photos does NOT mean laxer everywhere. A frame with nothing reviewable yet, and a
        // target that does not resolve, both stay refused — fail-closed is the house rule.
        XCTAssertFalse(StillOnlyEditAvailability.Verdict.rendering.isAvailable(for: .focus))
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.rendering.refusalHint(for: .focus),
                       StillOnlyEditAvailability.Tool.focus.renderingRefusalHint)
        XCTAssertFalse(StillOnlyEditAvailability.Verdict.noPhoto.isAvailable(for: .focus))
        XCTAssertTrue(StillOnlyEditAvailability.Verdict.available.isAvailable(for: .focus))
        XCTAssertFalse(StillOnlyEditAvailability.allows(nil, for: .focus))
        XCTAssertTrue(StillOnlyEditAvailability.allows(Self.frame(), for: .focus))
        XCTAssertFalse(StillOnlyEditAvailability.allows(Self.frame(isVideo: true), for: .focus))
        XCTAssertTrue(StillOnlyEditAvailability.allows(Self.frame(isVideo: true, isLivePhoto: true), for: .focus))
    }

    func test_theBareIsAvailableStaysTheStrictStillAnswer() {
        // `isAvailable` (no tool) is the LEAK tools' rule and must not quietly widen to Focus's. A Live Photo is
        // still "not a plain still", whatever Focus thinks of it.
        XCTAssertFalse(StillOnlyEditAvailability.Verdict.livePhoto.isAvailable)
        XCTAssertTrue(StillOnlyEditAvailability.Verdict.livePhoto.isAvailable(for: .focus))
        XCTAssertFalse(StillOnlyEditAvailability.allows(Self.frame(isVideo: true, isLivePhoto: true)))
    }

    // MARK: - the copy each refusal carries, per tool

    func test_removalRefusedMediaCarriesTheFounderVoiceReason() {
        let expected = "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion."
        XCTAssertEqual(StillOnlyEditAvailability.Tool.personRemoval.motionRefusalHint, expected)
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.livePhoto.refusalHint(for: .personRemoval), expected)
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.video.refusalHint(for: .personRemoval), expected)
        // The transient case gets its own honest line — it really does open later.
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.rendering.refusalHint(for: .personRemoval),
                       StillOnlyEditAvailability.Tool.personRemoval.renderingRefusalHint)
    }

    func test_blurRefusedMediaCarriesItsOwnFounderVoiceReason() {
        // Blur's sentence is NOT removal's: "we can't remove someone from a video" is simply untrue of a blur.
        // Same shape, same voice, its own claim — a mask you add here would not reach the motion.
        let expected = "Photos only for now — a blur you add here wouldn't reach a video, or a Live Photo's motion."
        XCTAssertEqual(StillOnlyEditAvailability.Tool.manualBlur.motionRefusalHint, expected)
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.livePhoto.refusalHint(for: .manualBlur), expected)
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.video.refusalHint(for: .manualBlur), expected)
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.rendering.refusalHint(for: .manualBlur),
                       StillOnlyEditAvailability.Tool.manualBlur.renderingRefusalHint)
        // ...and the two tools never share a sentence, which is what stops one being quietly reused for the
        // other and telling the user something false about the tool they actually touched.
        XCTAssertNotEqual(StillOnlyEditAvailability.Tool.manualBlur.motionRefusalHint,
                          StillOnlyEditAvailability.Tool.personRemoval.motionRefusalHint)
        XCTAssertNotEqual(StillOnlyEditAvailability.Tool.manualBlur.renderingRefusalHint,
                          StillOnlyEditAvailability.Tool.personRemoval.renderingRefusalHint)
    }

    func test_availableAndNoPhotoCarryNoCopy_forEitherTool() {
        // An enabled tool has nothing to excuse, and an empty table's limit is "there is nothing here" — not a
        // media rule — so inventing copy for it would be noise.
        for tool in [StillOnlyEditAvailability.Tool.personRemoval, .manualBlur, .focus] {
            XCTAssertNil(StillOnlyEditAvailability.Verdict.available.refusalHint(for: tool))
            XCTAssertNil(StillOnlyEditAvailability.Verdict.noPhoto.refusalHint(for: tool))
            XCTAssertNil(StillOnlyEditAvailability.Verdict.available.statusWord(for: tool))
            XCTAssertNil(StillOnlyEditAvailability.Verdict.noPhoto.statusWord(for: tool))
        }
    }

    func test_compactStatusWord_fitsTheOneLineTile_andIsToolIndependent() {
        // The pill's L2 status line is `lineLimit(1)` inside a grid cell, so the tile shows the SHORT reason and
        // the sentence rides the transient hint capsule. Keep it short enough to survive that cell. The WORDS are
        // tool-independent — "Photos only" is equally true of removal, blur and Focus, and a one-line cell has no
        // room to be more specific. Only WHETHER there is a word to show varies, and only on a Live Photo.
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.livePhoto.statusWord(for: .personRemoval), "Photos only")
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.livePhoto.statusWord(for: .manualBlur), "Photos only")
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.video.statusWord(for: .personRemoval), "Photos only")
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.video.statusWord(for: .focus), "Photos only")
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.rendering.statusWord(for: .personRemoval), "Still finishing")
        XCTAssertEqual(StillOnlyEditAvailability.Verdict.rendering.statusWord(for: .focus), "Still finishing")
        for word in ["Photos only", "Still finishing"] {
            XCTAssertLessThanOrEqual(word.count, 16, "\(word) will truncate in the L2 tile's status line")
        }
    }

    // MARK: - the Light Table adapter

    func test_frameAdapter_readsTheFramesOwnMediaFlags() {
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: Self.frame()), .available)
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: Self.frame(isVideo: true, isLivePhoto: true)),
                       .livePhoto)
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: Self.frame(isVideo: true)), .video)
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: Self.frame(state: .rendering)), .rendering)

        XCTAssertTrue(StillOnlyEditAvailability.allows(Self.frame()))
        XCTAssertFalse(StillOnlyEditAvailability.allows(Self.frame(isVideo: true, isLivePhoto: true)))
        XCTAssertFalse(StillOnlyEditAvailability.allows(Self.frame(isVideo: true)))
        XCTAssertFalse(StillOnlyEditAvailability.allows(Self.frame(state: .rendering)))
    }

    func test_noFrame_failsClosed() {
        // Several gates hold a target that may not resolve (an empty table, a stale id). NO frame means NO
        // edit — never a fall-through to "available".
        XCTAssertEqual(StillOnlyEditAvailability.verdict(for: nil), .noPhoto)
        XCTAssertFalse(StillOnlyEditAvailability.allows(nil))
    }

    // MARK: - fixtures

    static func frame(isVideo: Bool = false,
                      isLivePhoto: Bool = false,
                      state: PocketState = .undecided) -> LightTableFrame {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let item = PocketItem(id: UUID(), thumbnail: ctx.makeImage()!, state: state,
                              createdAt: Date(timeIntervalSince1970: 0), faces: [], displayOrder: 0,
                              isVideo: isVideo, isLivePhoto: isLivePhoto)
        return LightTableFrame(item)
    }
}
