import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// THE PAIRING between `LightTableSession.undoEdit` (the host toolbar's Undo) and the loupe's working copy.
///
/// The suite used to prove each half separately and neither together: `LightTableSessionEditUndoTests` drove the
/// session and asserted on the session, while NOTHING mounted `LightTableInspectEditor` — so its private
/// `@State editFaces` / `display` cache had no coverage at all. That gap is exactly where the defect lived: the
/// undo worked, the loupe never looked, and the erased person did not come back.
///
/// These tests assert the JOIN. `LoupeEditStackResync` is the pure seam the loupe uses to adopt the session's
/// restored state, so the law is provable without a SwiftUI host.
@MainActor
final class LoupeEditStackResyncTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    private final class PassThroughObscurer: ImageObscuring {
        /// Every rect the obscurer was asked to cover, per call — how a test can tell "the person was erased"
        /// (removal excludes them from the obscure set) from "the person is merely blurred".
        var lastBoxes: [CGRect] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            lastBoxes = boxes; return image
        }
    }

    private final class SpyRemover: PersonRemoving {
        var result: RemovalOutcome
        /// How many times the INPAINTER ran. The second-order defect is "the erase happened again, silently",
        /// so this counter is the assertion that matters most in this file.
        var eraseCalls = 0
        init(result: RemovalOutcome) { self.result = result }
        func remove(targetFaceRect: CGRect, keptFaceRects: [CGRect], from image: CGImage) -> RemovalOutcome {
            eraseCalls += 1; return result
        }
        func remove(targetMask: CIImage, keptUnionMask: CIImage?, from image: CGImage) -> RemovalOutcome {
            eraseCalls += 1; return result
        }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LoupeEditStackResyncTests")
        defaults.removePersistentDomain(forName: "LoupeEditStackResyncTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("loupe-resync-\(UUID().uuidString)")
    }
    override func tearDown() {
        defaults.removePersistentDomain(forName: "LoupeEditStackResyncTests")
        try? FileManager.default.removeItem(at: storeDir)
        super.tearDown()
    }

    private func blank(_ side: Int, r: CGFloat = 0.3, g: CGFloat = 0.3, b: CGFloat = 0.3) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private let keptRect = CGRect(x: 5, y: 5, width: 16, height: 16)
    private let strangerRect = CGRect(x: 30, y: 10, width: 14, height: 14)
    private let strangerFaceID = UUID()

    private func seed(in store: EncryptedPocketStore) throws -> UUID {
        let img = blank(64)
        let kept = FaceRecord(rect: keptRect, isMatch: true, isHidden: false,
                              source: "detected", shape: "rect", name: "Mia")
        let stranger = FaceRecord(id: strangerFaceID, rect: strangerRect, isMatch: false, isHidden: true,
                                  source: "detected", shape: "rect")
        return try store.putUndecided(original: img, render: img, faces: [kept, stranger])
    }

    /// The loupe's own working copy after IT erased someone: the mirror carries `isRemoved`, and the person is
    /// dropped from the obscure set. This is what the view holds in `@State` at the moment the host Undo lands.
    private func loupeMirrorAfterErase(from session: LightTableSession, photoID: UUID) -> [ReviewFace] {
        var faces = (session.frames.first { $0.id == photoID }?.faces ?? []).map(FaceBridge.face)
        guard let i = faces.firstIndex(where: { $0.id == strangerFaceID }) else { return faces }
        faces[i].isRemoved = true
        faces[i].isHidden = false
        return faces
    }

    private func resynced(_ session: LightTableSession, _ photoID: UUID) throws -> LoupeWorkingCopy {
        let frame = try XCTUnwrap(session.editTargetFrame(inspectingID: photoID))
        return LoupeEditStackResync.workingCopy(
            for: frame,
            styleToken: session.effectiveStyle(for: photoID).token,
            dof: session.isDepthOfField(photoID),
            brushFingerprint: session.dofBrushFingerprint(for: photoID))
    }

    // MARK: - the pop signal

    func test_popped_isTrueOnlyForAnUndoOnThePhotoOnScreen() {
        let a = UUID(), b = UUID()
        XCTAssertTrue(LoupeEditStackResync.popped(
            from: .init(photoID: a, depth: 1), to: .init(photoID: a, depth: 0)),
            "an op popped off the photo on screen IS the signal")
        XCTAssertFalse(LoupeEditStackResync.popped(
            from: .init(photoID: a, depth: 0), to: .init(photoID: a, depth: 1)),
            "a PUSH is the loupe's own edit — it already wrote both sides")
        XCTAssertFalse(LoupeEditStackResync.popped(
            from: .init(photoID: a, depth: 1), to: .init(photoID: a, depth: 1)),
            "no depth change, nothing to adopt")
        // The reason the id is in the value at all: paging to a neighbour with a shallower stack looks EXACTLY
        // like an undo if you watch the depth alone, and `seed()` already owns that path.
        XCTAssertFalse(LoupeEditStackResync.popped(
            from: .init(photoID: a, depth: 2), to: .init(photoID: b, depth: 0)),
            "paging to another negative is not an undo on this one")
    }

    // MARK: - the coordinate-space invariant

    /// `editFaces[].rect` live in FULL-RES pixels, so the drawn image must be the full render or nothing. The
    /// dead `performRemovalUndo` reached for `frame.displayRender`, which falls back to the THUMBNAIL — that
    /// would have installed a ~400px image as the coordinate basis for every marker and every tap.
    func test_workingCopy_neverInstallsTheThumbnailAsTheDrawnImage() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        let session = LightTableSession(store: store, obscurer: PassThroughObscurer(), defaults: defaults)
        try session.load()   // leaves the frame dehydrated: thumbnail held, full render nil
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertNil(frame.render, "precondition: dehydrated")

        let copy = try resynced(session, id)
        XCTAssertNil(copy.display, "a dehydrated frame yields no drawn image — never the thumbnail")
        XCTAssertTrue(copy.needsRebuild, "the caller must re-obscure from the decrypted original instead")
    }

    // MARK: - THE PAIRING: a host undo must reach the loupe's working copy

    func test_hostUndoOfARemoval_reSeedsTheLoupeWithTheStrangerBack() async throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        let session = LightTableSession(store: store, obscurer: PassThroughObscurer(),
                                        remover: SpyRemover(result: .removed(blank(64, r: 0.9))),
                                        defaults: defaults)
        try session.load()
        session.stripPendingRemoval = .face(photoID: id, faceID: strangerFaceID)
        await session.confirmStripRemoval()
        XCTAssertEqual(session.editUndoDepth(for: id), 1, "precondition: a .removal is on the stack")

        // What the loupe is holding at this instant — its own mirror, saying "removed".
        let mirror = loupeMirrorAfterErase(from: session, photoID: id)
        XCTAssertTrue(mirror.contains { $0.isRemoved })

        // THE HOST UNDO. It goes straight to the session; the loupe is told nothing.
        let before = LoupeEditStackResync.StackDepth(photoID: id, depth: session.editUndoDepth(for: id))
        XCTAssertTrue(session.undoEdit(on: id))
        let after = LoupeEditStackResync.StackDepth(photoID: id, depth: session.editUndoDepth(for: id))

        // THE DEFECT, named: the token the loupe used to key its refresh is computed over its OWN mirror, which
        // the session undo never touches. It cannot fire. The stack depth can, and did.
        XCTAssertEqual(mirror.filter(\.isRemoved).count, 1,
                       "the loupe's private mirror still says removed — a token over it can never see the undo")
        XCTAssertTrue(LoupeEditStackResync.popped(from: before, to: after),
                      "the stack depth is the signal that actually moves")

        // THE RE-SEED. The person is back in the working copy, obscured rather than erased, and the drawn image
        // is the session's restored render.
        let copy = try resynced(session, id)
        XCTAssertFalse(copy.faces.contains { $0.isRemoved }, "no face is still marked removed")
        let stranger = try XCTUnwrap(copy.faces.first { $0.id == strangerFaceID })
        XCTAssertTrue(stranger.isHidden, "the stranger came back OBSCURED, not revealed (fail-closed)")
        XCTAssertEqual(copy.removedKey, 0, "the display cache key matches the re-seeded faces")
        XCTAssertEqual(copy.blurKey, copy.faces.filter(\.isHidden).map(\.rect),
                       "the blur key matches the editor's own `blurRects` derivation")
        XCTAssertEqual(copy.styleToken, session.effectiveStyle(for: id).token)
        let restored = try XCTUnwrap(session.editTargetFrame(inspectingID: id))
        if let render = restored.render {
            XCTAssertTrue(copy.display === render, "the drawn image IS the session's restored render")
        } else {
            XCTAssertNil(copy.display, "dehydrated: rebuild from the original rather than draw a thumbnail")
        }
    }

    /// THE SECOND-ORDER DEFECT — the one that loses the photo. After an invisible undo the loupe's mirror still
    /// said `isRemoved`, so the NEXT edit's `persistIfChanged` re-rendered from it and SILENTLY RE-ERASED the
    /// person — persisted, with no new stack op behind it, so the Undo chip was gone and the person was
    /// unrecoverable. A fix that only repaints the pixel cache leaves this open; only re-seeding closes it.
    func test_anEditAfterTheUndo_doesNotSilentlyReEraseThePerson() async throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        let obscurer = PassThroughObscurer()
        let remover = SpyRemover(result: .removed(blank(64, r: 0.9)))
        let session = LightTableSession(store: store, obscurer: obscurer, remover: remover, defaults: defaults)
        try session.load()
        session.stripPendingRemoval = .face(photoID: id, faceID: strangerFaceID)
        await session.confirmStripRemoval()
        XCTAssertEqual(remover.eraseCalls, 1, "precondition: the erase ran once")
        XCTAssertTrue(session.undoEdit(on: id))
        let erasesAfterUndo = remover.eraseCalls

        // CONTROL — the STALE mirror (what the loupe held before this fix). A later edit re-renders from it and
        // the inpainter runs AGAIN: the person is erased a second time, off the back of no user action.
        let stale = loupeMirrorAfterErase(from: session, photoID: id)
        _ = session.rerender(original: blank(64), faces: stale,
                             style: session.effectiveStyle(for: id), for: id)
        XCTAssertEqual(remover.eraseCalls, erasesAfterUndo + 1,
                       "control: rendering from the stale mirror DOES re-erase — this is the data-loss path")
        XCTAssertFalse(obscurer.lastBoxes.contains(strangerRect),
                       "control: re-erased, so the stranger is not even in the obscure set")

        // THE FIX — render from the RE-SEEDED working copy instead. No erase, and the stranger is obscured.
        let resyncedCopy = try resynced(session, id)
        let erasesBefore = remover.eraseCalls
        XCTAssertNotNil(session.rerender(original: blank(64), faces: resyncedCopy.faces,
                                         style: session.effectiveStyle(for: id), for: id))
        XCTAssertEqual(remover.eraseCalls, erasesBefore,
                       "the re-seeded copy carries no removal, so a later edit cannot re-erase the person")
        XCTAssertTrue(obscurer.lastBoxes.contains(strangerRect),
                      "the stranger is back in the obscure set — covered, not erased")
    }
}
