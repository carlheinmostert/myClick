// MyClickTests/PhotoLibrarySaverTests.swift
import XCTest
import CoreGraphics
import Photos
@testable import MyClick

/// Exercises `PhotoLibrarySaver`'s failure handling through the `PhotoLibraryWriting` seam, so the
/// permission-denied and write-failure paths are pinned without the real `PHPhotoLibrary` (which
/// needs an entitled, user-authorised device). The saver is the last step before the obscured photo
/// leaves the device; "fail loud, never silently drop" is the contract under test here.
final class PhotoLibrarySaverTests: XCTestCase {

    /// A 1x1 image is enough — the encode is real but the destination is a fake library, so only the
    /// throw/no-throw control flow is under test, not Photos persistence.
    private func image(_ w: Int = 1, _ h: Int = 1) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// A fake Photos library with a fixed authorization status and a fixed `performChanges` outcome.
    /// Records whether `performChanges` was reached so a denial can be proven to short-circuit BEFORE
    /// any write is attempted.
    private final class FakePhotoLibrary: PhotoLibraryWriting {
        let status: PHAuthorizationStatus
        let performChangesSucceeds: Bool
        private(set) var performChangesCalled = false

        struct WriteFailed: Error {}

        init(status: PHAuthorizationStatus, performChangesSucceeds: Bool = true) {
            self.status = status
            self.performChangesSucceeds = performChangesSucceeds
        }

        func addAuthorizationStatus() -> PHAuthorizationStatus { status }

        func performChanges(_ changes: @escaping () -> Void) async throws {
            // Deliberately do NOT execute `changes()`: it contains real Photos-framework calls
            // (`PHAssetCreationRequest.forAsset()`) that the framework only permits inside a genuine
            // `performChanges` block. We're testing the saver's throw/no-throw control flow around the
            // write, not the change block itself, so simulating the outcome is enough.
            performChangesCalled = true
            if !performChangesSucceeds { throw WriteFailed() }
        }
    }

    // MARK: - Permission denied

    func test_deniedAuthorization_throwsAndNeverWrites() async {
        let lib = FakePhotoLibrary(status: .denied)
        let saver = PhotoLibrarySaver(library: lib)
        do {
            try await saver.save(image())
            XCTFail("save must throw when add-only access is denied")
        } catch {
            // The throw is the contract; the discriminated case is intentionally not asserted.
        }
        XCTAssertFalse(lib.performChangesCalled,
                       "a denied status must short-circuit BEFORE attempting any write")
    }

    func test_restrictedAuthorization_throwsAndNeverWrites() async {
        // `.restricted` (e.g. MDM / parental controls) is as unwritable as `.denied` — fail closed.
        let lib = FakePhotoLibrary(status: .restricted)
        let saver = PhotoLibrarySaver(library: lib)
        do {
            try await saver.save(image())
            XCTFail("save must throw when add-only access is restricted")
        } catch { /* expected */ }
        XCTAssertFalse(lib.performChangesCalled, "a restricted status must not attempt a write")
    }

    // MARK: - Write failure

    func test_performChangesFailure_throws() async {
        // Authorised, but the underlying write fails (the real framework throws when its completion
        // reports success == false). The saver must surface that as a throw, not swallow it.
        let lib = FakePhotoLibrary(status: .authorized, performChangesSucceeds: false)
        let saver = PhotoLibrarySaver(library: lib)
        do {
            try await saver.save(image())
            XCTFail("save must throw when the underlying write fails")
        } catch { /* expected */ }
        XCTAssertTrue(lib.performChangesCalled, "an authorised save must reach the write before failing")
    }

    // MARK: - Happy path

    func test_authorizedAndWriteSucceeds_doesNotThrow() async throws {
        let lib = FakePhotoLibrary(status: .authorized, performChangesSucceeds: true)
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(image())   // no throw
        XCTAssertTrue(lib.performChangesCalled, "an authorised, successful save must reach the write")
    }

    func test_limitedAuthorization_isTreatedAsWritable() async throws {
        // `.limited` grants add-only writes (the user picked some assets but add-only still works).
        // It must NOT be treated as a denial — the obscured photo still gets written.
        let lib = FakePhotoLibrary(status: .limited, performChangesSucceeds: true)
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(image())   // no throw
        XCTAssertTrue(lib.performChangesCalled, "limited access still permits the add-only write")
    }
}
