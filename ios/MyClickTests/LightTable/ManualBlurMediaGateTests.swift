import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

/// MANUAL BLUR IS STILLS-ONLY, PROVEN ON THE REAL SESSION (founder decision 2026-07-27).
///
/// `StillOnlyEditSurfaceGateTests` re-composes the two UI surfaces; this file drives the actual model functions
/// every one of them ends at — `LightTableSession.placeManualMask`, `placeManualMaskCentered` and
/// `setDetectedFaceHidden` — against REAL pocket items: a still, a Live Photo, and a plain video.
///
/// WHY THIS MATTERS MORE THAN THE UI MIRRORS. A hand-placed mask persists through `applyFaceFix`, which writes
/// `renderBlob` and the thumbnail and NEVER `renderVideoBlob`, and no still-pixel edit re-renders the movie. So
/// on a Live Photo the mask covered the still while develop shipped the untreated movie beside it — and because
/// manual blur is the fallback for a person the DETECTOR MISSED, that person has no track on the movie either
/// and is FULLY VISIBLE there, while the provenance stamp counts the mask.
///
/// And on a plain VIDEO the tool refused only BY ACCIDENT: `decryptOriginal` throws on a phantom `originalBlob`,
/// which produced "Couldn't open that photo to add a blur" — a storage accident wearing the costume of a policy,
/// blaming the photo instead of naming the rule. These tests assert the refusal now happens BEFORE the decrypt
/// and carries the founder-voice reason.
///
/// ONE SEAM HAS SINCE MOVED. `setDetectedFaceHidden` branches a clip to the whole-track editorial path (A35)
/// before it ever consults this gate — see the note above those two tests below. Everything else here is the
/// original contract, unchanged.
@MainActor
final class ManualBlurMediaGateTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("blur-gate-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        return ctx.makeImage()!
    }

    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    /// A session wired with a no-op obscurer + Vision-free capture, so the persist path runs without CoreML.
    private func session(_ s: EncryptedPocketStore) throws -> LightTableSession {
        let session = LightTableSession(store: s, obscurer: NoopObscurer(),
                                        manualCapture: ManualFaceCapture(faceDetector: NoFaces(),
                                                                         bodyDetector: NoBodies()))
        try session.load()
        return session
    }

    private static let motionReason = StillOnlyEditAvailability.Tool.manualBlur.motionRefusalHint
    private static let detectedRect = CGRect(x: 1, y: 1, width: 4, height: 4)

    /// A reviewable Live Photo item: sealed as a rendering video with the Live flag, then given its render so
    /// it reaches `.undecided` — exactly the shape the Light Table shows after a Live capture finishes.
    private func putLivePhoto(_ s: EncryptedPocketStore) throws -> UUID {
        let id = try s.putRenderingVideo(originalMovie: Data([1, 2, 3]), placeholderThumbnail: img(),
                                         isLivePhoto: true)
        try s.setVideoRender(id: id, renderMovie: Data([4, 5, 6]), posterRender: img(16),
                             faces: [FaceRecord(rect: Self.detectedRect, isMatch: false, isHidden: false,
                                                source: "detected", shape: "rect")])
        return id
    }

    /// A reviewable plain VIDEO item — same shape without the Live flag.
    private func putVideo(_ s: EncryptedPocketStore) throws -> UUID {
        let id = try s.putRenderingVideo(originalMovie: Data([1, 2, 3]), placeholderThumbnail: img())
        try s.setVideoRender(id: id, renderMovie: Data([4, 5, 6]), posterRender: img(16),
                             faces: [FaceRecord(rect: Self.detectedRect, isMatch: false, isHidden: false,
                                                source: "detected", shape: "rect")])
        return id
    }

    // MARK: - placing a mask

    func test_placeManualMask_refusedOnALivePhoto_withTheRuleNamed() throws {
        let s = try store()
        let id = try putLivePhoto(s)
        let session = try session(s)
        XCTAssertEqual(session.frames.first(where: { $0.id == id })?.isLivePhoto, true)

        XCTAssertNil(session.placeManualMask(atImagePoint: CGPoint(x: 4, y: 4), on: id),
                     "a mask was placed on a Live Photo — it would cover the still while develop ships the movie")
        XCTAssertNil(session.placeManualMaskCentered(on: id))
        XCTAssertEqual(session.frames.first(where: { $0.id == id })?.faces.filter { $0.source == "manual" }.count, 0)
        XCTAssertEqual(session.lastError, Self.motionReason,
                       "the refusal must name the RULE, not blame the photo")
    }

    func test_placeManualMask_refusedOnAPlainVideo_beforeTheDecrypt() throws {
        // The whole point of gating video: it used to fail at `decryptOriginal` (a phantom `originalBlob`) and
        // say "Couldn't open that photo to add a blur". That message blamed the storage for a policy.
        let s = try store()
        let id = try putVideo(s)
        let session = try session(s)
        XCTAssertEqual(session.frames.first(where: { $0.id == id })?.isVideo, true)

        XCTAssertNil(session.placeManualMask(atImagePoint: CGPoint(x: 4, y: 4), on: id))
        XCTAssertEqual(session.lastError, Self.motionReason)
        XCTAssertNotEqual(session.lastError, "Couldn't open that photo to add a blur. Nothing was changed.",
                          "video is refused by policy now, not by a storage accident")
    }

    func test_placeManualMask_stillIsUnchanged() throws {
        // The regression guard: the everyday stills flow must be exactly as it was.
        let s = try store()
        let id = try s.putUndecided(original: img(64), render: img(64), faces: [])
        let session = try session(s)

        let placed = session.placeManualMask(atImagePoint: CGPoint(x: 32, y: 32), on: id)
        XCTAssertNotNil(placed)
        let faces = try XCTUnwrap(session.frames.first(where: { $0.id == id })?.faces)
        XCTAssertEqual(faces.count, 1)
        XCTAssertTrue(faces[0].isHidden)
        XCTAssertEqual(faces[0].source, "manual")
        XCTAssertNil(session.lastError)
    }

    // MARK: - blur / unblur of a detected face

    /// A CLIP NO LONGER REACHES THE STILLS-ONLY GATE HERE, and that is a later decision, not a regression of
    /// this one. A35 gave `setDetectedFaceHidden` a real video path: every frame whose `isVideo` is true is
    /// branched to `setVideoTrackHidden` BEFORE `allowManualBlur`, and that path edits the clip's own
    /// `videoTracks` timeline and re-enqueues the render movie — so there is no still/movie pair left to
    /// disagree, which is the leak this gate exists to stop. The gate is untouched on the other seven manual-blur
    /// seams (`placeManualMask`, `placeManualMaskCentered`, `canPlaceManualMask`, the loupe's four), all still
    /// proven above and in `StillOnlyEditSurfaceGateTests`.
    ///
    /// WHAT THESE TWO STILL PIN is everything the refusal was ever for: both directions refuse, nothing is
    /// persisted, and the message names a RULE rather than the storage accident underneath it. Only the sentence
    /// moved — "Photos only for now…" would now be a lie, because the toggle DOES work on a clip that carries a
    /// Pass-1 timeline. These fixtures carry none, so they land on the legacy-clip reason instead. The clip-with-
    /// timeline case is `StripVideoBlurToggleTests`; the offer-side half is `StripFaceMenuOnClipsTests`.
    private static let legacyClipReason =
        "This clip was made before myClick could follow people through a video, so nothing was changed."

    func test_setDetectedFaceHidden_refusedOnALivePhoto_inBothDirections() throws {
        // BOTH directions are refused. The blur direction was the leak; the unblur direction is the same tool
        // making the same still/movie pair disagree, so letting one half through would leave an incoherent
        // tool rather than a smaller gate.
        let s = try store()
        let id = try putLivePhoto(s)
        let session = try session(s)

        XCTAssertFalse(session.setDetectedFaceHidden(true, faceRect: Self.detectedRect, on: id))
        XCTAssertEqual(session.lastError, Self.legacyClipReason)
        session.lastError = nil
        XCTAssertFalse(session.setDetectedFaceHidden(false, faceRect: Self.detectedRect, on: id))
        XCTAssertEqual(session.lastError, Self.legacyClipReason)
        // Nothing was persisted either way — the case that matters most here, because a Live Photo HAS a
        // decryptable still original, so the old still path succeeded and wrote a poster-only blur the movie
        // never honoured.
        let face = try XCTUnwrap(session.frames.first(where: { $0.id == id })?.faces.first)
        XCTAssertFalse(face.isHidden)
    }

    func test_setDetectedFaceHidden_refusedOnAPlainVideo() throws {
        let s = try store()
        let id = try putVideo(s)
        let session = try session(s)

        XCTAssertFalse(session.setDetectedFaceHidden(true, faceRect: Self.detectedRect, on: id))
        XCTAssertEqual(session.lastError, Self.legacyClipReason)
        XCTAssertNotEqual(session.lastError, "Couldn't open that photo to change the blur. Nothing was changed.",
                          "a clip is refused by policy, never by a storage accident that blames the photo")
    }

    func test_setDetectedFaceHidden_stillIsUnchanged() throws {
        let s = try store()
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [FaceRecord(rect: Self.detectedRect, isMatch: false, isHidden: false,
                                                       source: "detected", shape: "rect")])
        let session = try session(s)

        XCTAssertTrue(session.setDetectedFaceHidden(true, faceRect: Self.detectedRect, on: id))
        XCTAssertEqual(session.frames.first(where: { $0.id == id })?.faces.first?.isHidden, true)
        XCTAssertNil(session.lastError)
    }

    // MARK: - the pure read the strip tap consults

    func test_canPlaceManualMask_followsTheMediaKind() throws {
        let s = try store()
        let still = try s.putUndecided(original: img(), render: img(), faces: [])
        let live = try putLivePhoto(s)
        let video = try putVideo(s)
        let session = try session(s)

        XCTAssertTrue(session.canPlaceManualMask(on: still))
        XCTAssertFalse(session.canPlaceManualMask(on: live))
        XCTAssertFalse(session.canPlaceManualMask(on: video))
        XCTAssertFalse(session.canPlaceManualMask(on: UUID()))   // fail closed on an id that does not resolve
    }
}

/// A trivial obscurer that returns the image unchanged — enough to drive the persist path without invoking the
/// real CoreImage segmentation pipeline (the gate's CONTRACT is "nothing is persisted", not the blur bytes).
private struct NoopObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}

/// Empty detectors so `ManualFaceCapture` always falls to its default ellipse — deterministic and Vision-free.
private struct NoFaces: FaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [] }
}
private struct NoBodies: HumanBodyDetecting {
    func detectBodies(in image: CGImage) -> [CGRect] { [] }
}
