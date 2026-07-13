import AVFoundation
import CoreGraphics
import CoreVideo
import Photos
import XCTest
@testable import MyClick

/// The video analogue of `ProvenanceWriterReaderTests`: prove the SAME identity-free stamp the stills carry is
/// written into a developed MOVIE's QuickTime `mdta` + XMP metadata and round-trips through `ProvenanceReader`,
/// including the accountable photographer email (X57 / ADR-0025). Covers the pure writer/reader, the
/// `PhotoLibrarySaver` video leak-boundary embed, and the full store develop path.
final class ProvenanceVideoWriterReaderTests: XCTestCase {

    private let clickID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
    private let photographer = "carl@myclickapp.com"

    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prov-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func sampleStamp() -> ProvenanceStamp {
        ProvenanceStamp(mode: .capture, clickIDs: [clickID], kept: 3, obscured: 2,
                        timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging",
                        photographerEmail: photographer)
    }

    // MARK: - Pure writer + reader round-trip

    func test_embedThenRead_roundTripsTheStamp_inclPhotographerEmail() async throws {
        let source = try tinyMovie(named: "src")
        let stampedURL = try await ProvenanceVideoWriter.embed(sampleStamp(), intoVideoAt: source)
        let readback = await ProvenanceReader.read(fromVideoAt: stampedURL)
        let read = try XCTUnwrap(readback, "the stamped movie must carry a readable provenance stamp")
        XCTAssertEqual(read.mode, .capture)
        XCTAssertEqual(read.clickIDs, [clickID])
        XCTAssertEqual(read.kept, 3)
        XCTAssertEqual(read.obscured, 2)
        XCTAssertEqual(read.photographerEmail, photographer)
    }

    /// The video token MUST be byte-identical to the stills token for the same stamp — one stamp, one codec.
    func test_quickTimeContainer_carriesTheToken_matchingTheStillsToken() async throws {
        let stamp = sampleStamp()
        let stillsToken = try stamp.encode()   // exactly what the JPEG EXIF/XMP path writes
        let stampedURL = try await ProvenanceVideoWriter.embed(stamp, intoVideoAt: tinyMovie(named: "qt"))

        let items = try await AVURLAsset(url: stampedURL).loadMetadata(for: .quickTimeMetadata)
        let id = try XCTUnwrap(AVMetadataItem.identifier(forKey: ProvenanceNamespace.quickTimeKey,
                                                         keySpace: .quickTimeMetadata))
        let item = try XCTUnwrap(AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first)
        let raw = try await item.load(.stringValue)
        let rawToken = try XCTUnwrap(raw)
        XCTAssertEqual(rawToken, stillsToken, "the QuickTime mdta token must equal the stills token")
        XCTAssertNotNil(ProvenanceStamp(token: rawToken))
    }

    /// The XMP-for-video container holds the token on its own — walk the com.adobe.xmp mdta item and parse it.
    func test_xmpContainer_carriesTheToken_independently() async throws {
        let stampedURL = try await ProvenanceVideoWriter.embed(sampleStamp(), intoVideoAt: tinyMovie(named: "xmp"))
        let items = try await AVURLAsset(url: stampedURL).loadMetadata(for: .quickTimeMetadata)
        let id = try XCTUnwrap(AVMetadataItem.identifier(forKey: ProvenanceNamespace.videoXMPKey,
                                                         keySpace: .quickTimeMetadata))
        let item = try XCTUnwrap(AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first)
        let packetValue = try await item.load(.stringValue)
        let packet = try XCTUnwrap(packetValue)
        let token = try XCTUnwrap(ProvenanceNamespace.tokenFromXMPPacket(packet),
                                  "the XMP packet must contain the myclick:provenance token")
        XCTAssertEqual(ProvenanceStamp(token: token)?.photographerEmail, photographer)
    }

    func test_unstampedMovie_readsAsNil() async throws {
        let plain = try tinyMovie(named: "plain")
        let stamp = await ProvenanceReader.read(fromVideoAt: plain)
        XCTAssertNil(stamp, "an unstamped movie is 'no stamp found', never a fabricated one")
    }

    /// The passthrough embed must MERGE the stamp with the movie's existing metadata, not replace it — proven by
    /// a pre-existing content-identifier item surviving alongside the freshly-added stamp (the Live Photo case).
    func test_embed_preservesExistingMetadata() async throws {
        let source = try tinyMovie(named: "merge", extraMetadata: [Self.contentIdentifierItem("EXISTING-ID")])
        let stampedURL = try await ProvenanceVideoWriter.embed(sampleStamp(), intoVideoAt: source)

        let items = try await AVURLAsset(url: stampedURL).loadMetadata(for: .quickTimeMetadata)
        let survived = items.first { ($0.key as? String) == "com.apple.quicktime.content.identifier" }
        let survivedValue = try await survived?.load(.stringValue)
        XCTAssertEqual(survivedValue, "EXISTING-ID", "existing metadata must survive the stamp embed")
        let mergedStamp = await ProvenanceReader.read(fromVideoAt: stampedURL)
        XCTAssertNotNil(mergedStamp)
    }

    // MARK: - PhotoLibrarySaver video leak-boundary embed

    func test_saveVideo_embedsStampIntoWrittenMovie() async throws {
        let lib = RecordingVideoLibrary()
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(videoAt: tinyMovie(named: "save"), stamp: sampleStamp())

        let bytes = try XCTUnwrap(lib.savedVideoData, "the saver must hand movie bytes to the library")
        let out = dir.appendingPathComponent("readback.mov")
        try bytes.write(to: out)
        let readback = await ProvenanceReader.read(fromVideoAt: out)
        let read = try XCTUnwrap(readback, "the written movie must carry the stamp")
        XCTAssertEqual(read.mode, .capture)
        XCTAssertEqual(read.photographerEmail, photographer)
    }

    func test_saveVideo_withNilStamp_passesThrough_andReadsAsNoStamp() async throws {
        let lib = RecordingVideoLibrary()
        let saver = PhotoLibrarySaver(library: lib)
        try await saver.save(videoAt: tinyMovie(named: "nil"), stamp: nil)
        let bytes = try XCTUnwrap(lib.savedVideoData)
        let out = dir.appendingPathComponent("nil.mov")
        try bytes.write(to: out)
        let readback = await ProvenanceReader.read(fromVideoAt: out)
        XCTAssertNil(readback)
    }

    // MARK: - Full store develop path (plain video)

    func test_developVideo_endToEnd_stampsMovieWithPhotographerEmail() async throws {
        let store = try EncryptedPocketStore(directory: dir.appendingPathComponent("store"),
                                             keyProvider: InMemoryStoreKeyProvider())
        let render = try VideoRenderWorkerTests.makeSyntheticClip(frames: 4)
        let id = try store.putRenderingVideo(originalMovie: render, placeholderThumbnail: solid(16, 128),
                                             mode: "c", clickRefs: [clickID])
        try store.setVideoRender(id: id, renderMovie: render, posterRender: solid(24, 200), faces: [])
        try store.stamp(id)

        let lib = RecordingVideoLibrary()
        let saver = PhotoLibrarySaver(library: lib)   // conforms to VideoSaving
        try await store.saveOneToPhotos(id, using: saver, videoSaver: saver, photographerEmail: photographer)

        let bytes = try XCTUnwrap(lib.savedVideoData, "the develop path must write a movie to the library")
        let out = dir.appendingPathComponent("e2e.mov")
        try bytes.write(to: out)
        let readback = await ProvenanceReader.read(fromVideoAt: out)
        let read = try XCTUnwrap(readback)
        XCTAssertEqual(read.mode, .capture)
        XCTAssertEqual(read.clickIDs, [clickID])
        XCTAssertEqual(read.photographerEmail, photographer)
    }

    // MARK: - Helpers

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// A short real `.mov` on disk (H.264), optionally carrying seed metadata. Returns the file URL under `dir`.
    private func tinyMovie(named: String, extraMetadata: [AVMetadataItem] = []) throws -> URL {
        let url = dir.appendingPathComponent("\(named).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.metadata = extraMetadata
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                        AVVideoWidthKey: 64, AVVideoHeightKey: 48])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: 64,
                                          kCVPixelBufferHeightKey as String: 48])
        writer.add(input)
        guard writer.startWriting() else { throw try XCTUnwrap(writer.error) }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<4 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
            var pb: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb) == kCVReturnSuccess,
                  let buf = pb else { continue }
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddress(buf) {
                memset(base, Int32(40 + i * 20), CVPixelBufferGetDataSize(buf))
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else { throw try XCTUnwrap(writer.error) }
        return url
    }

    private static func contentIdentifierItem(_ id: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = "com.apple.quicktime.content.identifier" as NSString
        item.value = id as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }
}

/// A fake Photos library that captures the (stamped) movie the saver hands over, via the `recordVideoResource`
/// seam. It reads the bytes SYNCHRONOUSLY inside the seam because the saver deletes its temp on return; always
/// authorized so the permission guard never short-circuits before the embed.
private final class RecordingVideoLibrary: PhotoLibraryWriting {
    private(set) var savedVideoData: Data?
    func addAuthorizationStatus() -> PHAuthorizationStatus { .authorized }
    // Deliberately do NOT run `changes()` — it calls PHAssetCreationRequest, permitted only inside a genuine
    // performChanges block. The bytes under test are captured by `recordVideoResource` before the block.
    func performChanges(_ changes: @escaping () -> Void) async throws {}
    func recordVideoResource(_ url: URL) { savedVideoData = try? Data(contentsOf: url) }
}
