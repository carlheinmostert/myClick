import XCTest
import CoreGraphics
@testable import MyClick

/// PERSON REMOVAL IS STILLS-ONLY (founder decision 2026-07-26, after the leak was shown).
///
/// The removal research scoped v1 to single photos, but nothing enforced it, and on motion media the gap was a
/// LEAK rather than a missing feature: an erase rewrites a Live Photo's still half only, `VideoRenderWorker` has
/// no removal path, and develop then publishes the erased still PAIRED with the untreated render movie — gone at
/// rest, present on play — while `ProvenanceStamp.from(record:)` counts the removal over that pair and asserts a
/// treatment the delivered motion does not carry.
///
/// `PersonRemovalAvailability` is the one predicate every surface consults (the toolbar's Remove tool, the
/// filmstrip's centre-plate brush, the loupe's removal overlay), so the rule cannot drift between them. It is
/// pure, which is why the whole media matrix is proven here — the Light Table is not simulator-renderable.
final class PersonRemovalAvailabilityTests: XCTestCase {

    // MARK: - the raw predicate, one case per media kind

    func test_still_isTheOnlyAvailableKind() {
        XCTAssertEqual(
            PersonRemovalAvailability.verdict(isVideo: false, isLivePhoto: false, isRendering: false),
            .available)
        XCTAssertTrue(
            PersonRemovalAvailability.allows(isVideo: false, isLivePhoto: false, isRendering: false))
    }

    func test_livePhoto_isRefused() {
        // The pocket sets BOTH flags for a Live Photo; this is the shape production actually produces.
        XCTAssertEqual(
            PersonRemovalAvailability.verdict(isVideo: true, isLivePhoto: true, isRendering: false),
            .livePhoto)
        XCTAssertFalse(
            PersonRemovalAvailability.allows(isVideo: true, isLivePhoto: true, isRendering: false))
    }

    func test_plainVideo_isRefused() {
        XCTAssertEqual(
            PersonRemovalAvailability.verdict(isVideo: true, isLivePhoto: false, isRendering: false),
            .video)
        XCTAssertFalse(
            PersonRemovalAvailability.allows(isVideo: true, isLivePhoto: false, isRendering: false))
    }

    func test_stillRendering_isRefused() {
        // No reviewable render exists yet, so there is nothing to erase against. Fail closed.
        XCTAssertEqual(
            PersonRemovalAvailability.verdict(isVideo: false, isLivePhoto: false, isRendering: true),
            .rendering)
        XCTAssertFalse(
            PersonRemovalAvailability.allows(isVideo: false, isLivePhoto: false, isRendering: true))
    }

    func test_livePhotoWins_overRenderingAndPlainVideo() {
        // ORDERING IS A COPY DECISION, not an accident. A still-rendering Live Photo must NOT be told "still
        // finishing" (which promises removal opens later) — its refusal is permanent, so the durable media
        // reason wins over the transient one.
        XCTAssertEqual(
            PersonRemovalAvailability.verdict(isVideo: true, isLivePhoto: true, isRendering: true),
            .livePhoto)
        // And a rendering plain video reads as a video, not as "still finishing".
        XCTAssertEqual(
            PersonRemovalAvailability.verdict(isVideo: true, isLivePhoto: false, isRendering: true),
            .video)
    }

    func test_livePhotoFlagAloneIsEnough() {
        // The gate must not depend on callers also setting `isVideo` — trust the Live Photo flag on its own.
        XCTAssertEqual(
            PersonRemovalAvailability.verdict(isVideo: false, isLivePhoto: true, isRendering: false),
            .livePhoto)
    }

    // MARK: - the copy each refusal carries

    func test_refusedMediaCarriesTheFounderVoiceReason() {
        let expected = "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion."
        XCTAssertEqual(PersonRemovalAvailability.motionRefusalHint, expected)
        XCTAssertEqual(PersonRemovalAvailability.Verdict.livePhoto.refusalHint, expected)
        XCTAssertEqual(PersonRemovalAvailability.Verdict.video.refusalHint, expected)
        // The transient case gets its own honest line — it really does open later.
        XCTAssertEqual(PersonRemovalAvailability.Verdict.rendering.refusalHint,
                       PersonRemovalAvailability.renderingRefusalHint)
    }

    func test_availableAndNoPhotoCarryNoCopy() {
        // An enabled tool has nothing to excuse, and an empty table's limit is "there is nothing here" — not a
        // media rule — so inventing copy for it would be noise.
        XCTAssertNil(PersonRemovalAvailability.Verdict.available.refusalHint)
        XCTAssertNil(PersonRemovalAvailability.Verdict.available.statusWord)
        XCTAssertNil(PersonRemovalAvailability.Verdict.noPhoto.refusalHint)
        XCTAssertNil(PersonRemovalAvailability.Verdict.noPhoto.statusWord)
    }

    func test_compactStatusWord_fitsTheOneLineTile() {
        // The pill's L2 status line is `lineLimit(1)` inside a grid cell, so the tile shows the SHORT reason and
        // the sentence rides the transient hint capsule. Keep it short enough to survive that cell.
        XCTAssertEqual(PersonRemovalAvailability.Verdict.livePhoto.statusWord, "Photos only")
        XCTAssertEqual(PersonRemovalAvailability.Verdict.video.statusWord, "Photos only")
        XCTAssertEqual(PersonRemovalAvailability.Verdict.rendering.statusWord, "Still finishing")
        for word in ["Photos only", "Still finishing"] {
            XCTAssertLessThanOrEqual(word.count, 16, "\(word) will truncate in the L2 tile's status line")
        }
    }

    // MARK: - the Light Table adapter

    func test_frameAdapter_readsTheFramesOwnMediaFlags() {
        XCTAssertEqual(PersonRemovalAvailability.verdict(for: Self.frame()), .available)
        XCTAssertEqual(PersonRemovalAvailability.verdict(for: Self.frame(isVideo: true, isLivePhoto: true)),
                       .livePhoto)
        XCTAssertEqual(PersonRemovalAvailability.verdict(for: Self.frame(isVideo: true)), .video)
        XCTAssertEqual(PersonRemovalAvailability.verdict(for: Self.frame(state: .rendering)), .rendering)

        XCTAssertTrue(PersonRemovalAvailability.allows(Self.frame()))
        XCTAssertFalse(PersonRemovalAvailability.allows(Self.frame(isVideo: true, isLivePhoto: true)))
        XCTAssertFalse(PersonRemovalAvailability.allows(Self.frame(isVideo: true)))
        XCTAssertFalse(PersonRemovalAvailability.allows(Self.frame(state: .rendering)))
    }

    func test_noFrame_failsClosed() {
        // Several gates hold a target that may not resolve (an empty table, a stale id). NO frame means NO
        // removal — never a fall-through to "available".
        XCTAssertEqual(PersonRemovalAvailability.verdict(for: nil), .noPhoto)
        XCTAssertFalse(PersonRemovalAvailability.allows(nil))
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
