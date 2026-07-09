import XCTest
import AVFoundation
import CoreGraphics
import CoreVideo
@testable import MyClick

/// Round-trip for the video provenance path (ADR-0014 video amendment): bake the identity-free token
/// into a real QuickTime movie via `VideoProvenanceWriter`, read it back with `VideoProvenanceReader`.
final class VideoProvenanceWriterReaderTests: XCTestCase {

    private let clickID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

    private func sampleStamp() -> ProvenanceStamp {
        ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [clickID],
                        kept: 1, obscured: 2,
                        timestamp: Date(timeIntervalSince1970: 1_750_000_000),
                        appVersion: "1525 · staging")
    }

    /// A short real `.mov` (same generator shape as `VideoRenderWorkerTests`) so the remux runs against
    /// genuine H.264 bytes, not a fake container.
    private func makeClip(frames: Int = 4) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vp-src-\(UUID().uuidString).mov")
        let size = CGSize(width: 64, height: 48)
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
        let fps: Int32 = 15
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            guard let pool = adaptor.pixelBufferPool else { throw NSError(domain: "vp", code: 1) }
            var pb: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buffer = pb else {
                throw NSError(domain: "vp", code: 2)
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer),
               let ctx = CGContext(data: base, width: Int(size.width), height: Int(size.height),
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                       | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.setFillColor(gray: 0.4, alpha: 1)
                ctx.fill(CGRect(origin: .zero, size: size))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else {
            throw writer.error ?? NSError(domain: "vp", code: 3)
        }
        return url
    }

    func test_writeThenRead_roundTripsTheStamp() async throws {
        let src = try makeClip()
        defer { try? FileManager.default.removeItem(at: src) }
        let stamped = try await VideoProvenanceWriter.embed(sampleStamp(), intoMovieAt: src)
        defer { try? FileManager.default.removeItem(at: stamped) }

        let maybe = await VideoProvenanceReader.read(fromMovieAt: stamped)
        let read = try XCTUnwrap(maybe)
        XCTAssertEqual(read.mode, .capture)
        XCTAssertEqual(read.style, "mosaic.square")
        XCTAssertEqual(read.clickIDs, [clickID])
        XCTAssertEqual(read.kept, 1)
        XCTAssertEqual(read.obscured, 2)
        XCTAssertEqual(read.appVersion, "1525 · staging")
    }

    func test_unstampedMovie_readsAsNil() async throws {
        let src = try makeClip()
        defer { try? FileManager.default.removeItem(at: src) }
        let read = await VideoProvenanceReader.read(fromMovieAt: src)
        XCTAssertNil(read)
    }

    func test_mdtaContainer_carriesTheToken_independently() async throws {
        // Prove QuickTime Metadata holds the token on its own (primary container).
        let src = try makeClip()
        defer { try? FileManager.default.removeItem(at: src) }
        let stamped = try await VideoProvenanceWriter.embed(sampleStamp(), intoMovieAt: src)
        defer { try? FileManager.default.removeItem(at: stamped) }

        let asset = AVURLAsset(url: stamped)
        let items = try await asset.load(.metadata)
        let id = try XCTUnwrap(AVMetadataItem.identifier(
            forKey: ProvenanceNamespace.quickTimeMetadataKey,
            keySpace: .quickTimeMetadata))
        let item = try XCTUnwrap(items.first { $0.identifier == id })
        let maybeToken = try await item.load(.stringValue)
        let token = try XCTUnwrap(maybeToken)
        let parsed = try XCTUnwrap(ProvenanceStamp(token: token))
        XCTAssertEqual(parsed.clickIDs, [clickID])
    }
}
