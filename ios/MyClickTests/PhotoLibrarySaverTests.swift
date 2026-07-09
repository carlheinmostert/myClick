// MyClickTests/PhotoLibrarySaverTests.swift
import XCTest
import AVFoundation
import CoreGraphics
import CoreVideo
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

    /// A fake that records the exact JPEG bytes the saver is about to add as a resource, via the
    /// `recordResource` seam on `PhotoLibraryWriting` (the production library leaves it a no-op). This is
    /// the only way to assert on the WRITTEN bytes without a real `PHAssetCreationRequest`, since
    /// `performChanges`'s change block can't run outside the Photos framework. Always authorized so the
    /// permission guard never short-circuits before the encode.
    private final class RecordingPhotoLibrary: PhotoLibraryWriting {
        let status: PHAuthorizationStatus
        private(set) var savedData: Data?
        init(status: PHAuthorizationStatus = .authorized) { self.status = status }
        func addAuthorizationStatus() -> PHAuthorizationStatus { status }
        // Deliberately do NOT run `changes()` — it calls `PHAssetCreationRequest.forAsset()`, which the
        // Photos framework only permits inside a genuine `performChanges` block (otherwise it raises). The
        // bytes under test are captured by `recordResource` BEFORE the change block, so the block never
        // needs to run here.
        func performChanges(_ changes: @escaping () -> Void) async throws {}
        func recordResource(_ data: Data) { savedData = data }
    }

    // MARK: - Permission denied

    func test_deniedAuthorization_throwsAndNeverWrites() async {
        let lib = FakePhotoLibrary(status: .denied)
        let saver = PhotoLibrarySaver(library: lib)
        do {
            try await saver.save(image(), stamp: nil)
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
            try await saver.save(image(), stamp: nil)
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
            try await saver.save(image(), stamp: nil)
            XCTFail("save must throw when the underlying write fails")
        } catch { /* expected */ }
        XCTAssertTrue(lib.performChangesCalled, "an authorised save must reach the write before failing")
    }

    // MARK: - Happy path

    func test_authorizedAndWriteSucceeds_doesNotThrow() async throws {
        let lib = FakePhotoLibrary(status: .authorized, performChangesSucceeds: true)
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(image(), stamp: nil)   // no throw
        XCTAssertTrue(lib.performChangesCalled, "an authorised, successful save must reach the write")
    }

    func test_limitedAuthorization_isTreatedAsWritable() async throws {
        // `.limited` grants add-only writes (the user picked some assets but add-only still works).
        // It must NOT be treated as a denial — the obscured photo still gets written.
        let lib = FakePhotoLibrary(status: .limited, performChangesSucceeds: true)
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(image(), stamp: nil)   // no throw
        XCTAssertTrue(lib.performChangesCalled, "limited access still permits the add-only write")
    }

    // MARK: - Provenance stamp baked into the written bytes

    func test_save_embedsTheProvenanceStampIntoTheWrittenBytes() async throws {
        // The invariant: the bytes the saver hands to the library carry the stamp, readable back with
        // `ProvenanceReader`. The stamp must be baked in BEFORE `addResource`, on the bytes themselves —
        // `PHAssetCreationRequest` does not embed custom fields.
        let lib = RecordingPhotoLibrary()
        let saver = PhotoLibrarySaver(library: lib)
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [UUID()], kept: 1, obscured: 0,
                                    timestamp: Date(timeIntervalSince1970: 1), appVersion: "734 · staging")
        try await saver.save(image(16, 16), stamp: stamp)
        let data = try XCTUnwrap(lib.savedData, "the saver must hand JPEG bytes to the library")
        let read = try XCTUnwrap(ProvenanceReader.read(from: data), "written bytes must carry the stamp")
        XCTAssertEqual(read.mode, .capture)
        XCTAssertEqual(read.kept, 1)
    }

    func test_save_withNilStamp_writesPlainJPEG_andReadsAsNoStamp() async throws {
        // A nil stamp (a degraded edge that could not assemble one) writes the plain JPEG unchanged —
        // fail-open on the STAMP, never on the photo. The bytes carry no stamp.
        let lib = RecordingPhotoLibrary()
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(image(16, 16), stamp: nil)
        let data = try XCTUnwrap(lib.savedData)
        XCTAssertNil(ProvenanceReader.read(from: data))
    }

    // MARK: - Video provenance stamp baked into the written movie

    func test_saveVideo_embedsTheProvenanceStampIntoTheWrittenMovie() async throws {
        // Same invariant as stills: the bytes handed to the library carry the stamp, readable back with
        // `VideoProvenanceReader`. Bake happens BEFORE addResource.
        let lib = RecordingPhotoLibrary()
        let saver = PhotoLibrarySaver(library: lib)
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [UUID()], kept: 0, obscured: 1,
                                    timestamp: Date(timeIntervalSince1970: 1), appVersion: "1525 · staging")
        let src = try Self.makeMinimalClip()
        defer { try? FileManager.default.removeItem(at: src) }
        try await saver.save(videoAt: src, stamp: stamp)
        let data = try XCTUnwrap(lib.savedData, "the saver must hand movie bytes to the library")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let maybe = await VideoProvenanceReader.read(fromMovieAt: tmp)
        let read = try XCTUnwrap(maybe)
        XCTAssertEqual(read.mode, .capture)
        XCTAssertEqual(read.obscured, 1)
    }

    func test_saveVideo_withNilStamp_writesPlainMovie_andReadsAsNoStamp() async throws {
        let lib = RecordingPhotoLibrary()
        let saver = PhotoLibrarySaver(library: lib)
        let src = try Self.makeMinimalClip()
        defer { try? FileManager.default.removeItem(at: src) }
        try await saver.save(videoAt: src, stamp: nil)
        let data = try XCTUnwrap(lib.savedData)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let read = await VideoProvenanceReader.read(fromMovieAt: tmp)
        XCTAssertNil(read)
    }

    /// Tiny real `.mov` so the video-saver remux path runs against genuine H.264 bytes.
    private static func makeMinimalClip() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pls-\(UUID().uuidString).mov")
        let size = CGSize(width: 32, height: 24)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                        AVVideoWidthKey: Int(size.width),
                                                        AVVideoHeightKey: Int(size.height)])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: Int(size.width),
                                          kCVPixelBufferHeightKey as String: Int(size.height)])
        writer.add(input)
        guard writer.startWriting() else { throw XCTSkip("AVAssetWriter could not start on this host") }
        writer.startSession(atSourceTime: .zero)
        while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
        guard let pool = adaptor.pixelBufferPool else { throw NSError(domain: "pls", code: 1) }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buffer = pb else {
            throw NSError(domain: "pls", code: 2)
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: .zero)
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "pls", code: 3) }
        return url
    }
}
