import AVFoundation
import CoreGraphics
import ImageIO
import XCTest
@testable import MyClick

final class LivePhotoPairingTests: XCTestCase {
    func test_pairing_writesSharedIdentifierAndStillImageTime() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-pair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("source.mov")
        let still = directory.appendingPathComponent("paired.heic")
        let movie = directory.appendingPathComponent("paired.mov")
        try Self.writeTinyMovie(to: source)

        let identifier = UUID().uuidString
        let keyTime = CMTime(value: 1, timescale: 30)
        try LivePhotoPairing.writePairedStill(
            Self.solidImage(),
            contentIdentifier: identifier,
            to: still
        )
        try LivePhotoPairing.writePairedMovie(
            from: source,
            contentIdentifier: identifier,
            keyPhotoTime: keyTime,
            to: movie
        )

        let sourceRef = try XCTUnwrap(CGImageSourceCreateWithURL(still as CFURL, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil) as? [CFString: Any])
        let maker = try XCTUnwrap(
            properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any])
        XCTAssertEqual(maker[LivePhotoPairing.makerAppleAssetIdentifierKey] as? String,
                       identifier)

        let pairedAsset = AVURLAsset(url: movie)
        let identifierItem = pairedAsset.metadata.first { item in
            (item.key as? String) == LivePhotoPairing.contentIdentifierKey
                || (item.key as? NSString)?.description == LivePhotoPairing.contentIdentifierKey
        }
        XCTAssertEqual(identifierItem?.stringValue, identifier)

        let metadataTrack = try XCTUnwrap(
            pairedAsset.tracks(withMediaType: .metadata).first)
        let reader = try AVAssetReader(asset: pairedAsset)
        let output = AVAssetReaderTrackOutput(track: metadataTrack, outputSettings: nil)
        XCTAssertTrue(reader.canAdd(output))
        reader.add(output)
        let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
        XCTAssertTrue(reader.startReading())
        let group = try XCTUnwrap(adaptor.nextTimedMetadataGroup())
        XCTAssertEqual(CMTimeGetSeconds(group.timeRange.start),
                       CMTimeGetSeconds(keyTime), accuracy: 0.001)
        let stillTimeItem = group.items.first { item in
            (item.key as? String) == LivePhotoPairing.stillImageTimeKey
                || (item.key as? NSString)?.description == LivePhotoPairing.stillImageTimeKey
        }
        XCTAssertEqual(stillTimeItem?.numberValue?.intValue, -1)
    }

    // MARK: - Provenance (ADR-0014): BOTH halves of the developed Live Photo carry the stamp

    private static let clickID = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
    private static let photographer = "carl@myclickapp.com"

    private static func sampleStamp() -> ProvenanceStamp {
        ProvenanceStamp(mode: .capture, clickIDs: [clickID], kept: 2, obscured: 1,
                        timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging",
                        photographerEmail: photographer)
    }

    /// The paired STILL half carries BOTH the MakerApple content id (so Photos pairs it) AND the provenance
    /// stamp (readable back through the stills reader, including the photographer email).
    func test_pairedStill_carriesProvenanceStamp_alongsideContentId() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-still-prov-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let still = directory.appendingPathComponent("paired.heic")
        let identifier = UUID().uuidString
        try LivePhotoPairing.writePairedStill(Self.solidImage(), contentIdentifier: identifier,
                                              provenance: Self.sampleStamp(), to: still)

        // Content id still present (pairing intact).
        let ref = try XCTUnwrap(CGImageSourceCreateWithURL(still as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(ref, 0, nil) as? [CFString: Any])
        let maker = try XCTUnwrap(props[kCGImagePropertyMakerAppleDictionary] as? [String: Any])
        XCTAssertEqual(maker[LivePhotoPairing.makerAppleAssetIdentifierKey] as? String, identifier)

        // Provenance stamp present too.
        let stamp = try XCTUnwrap(ProvenanceReader.read(from: try Data(contentsOf: still)),
                                  "the Live Photo still half must carry the provenance stamp")
        XCTAssertEqual(stamp.mode, .capture)
        XCTAssertEqual(stamp.photographerEmail, Self.photographer)
    }

    /// The paired MOVIE half carries BOTH the content id AND the provenance stamp (QuickTime mdta + XMP),
    /// written in the same single pass as the pairing metadata.
    func test_pairedMovie_carriesProvenanceStamp_alongsideContentId() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-movie-prov-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("source.mov")
        let movie = directory.appendingPathComponent("paired.mov")
        try Self.writeTinyMovie(to: source)

        let identifier = UUID().uuidString
        let stampItems = try ProvenanceVideoWriter.metadataItems(for: Self.sampleStamp())
        try LivePhotoPairing.writePairedMovie(from: source, contentIdentifier: identifier,
                                              keyPhotoTime: CMTime(value: 1, timescale: 30),
                                              to: movie, extraMetadata: stampItems)

        let asset = AVURLAsset(url: movie)
        let idItem = asset.metadata.first { ($0.key as? String) == LivePhotoPairing.contentIdentifierKey }
        XCTAssertEqual(idItem?.stringValue, identifier, "content id must survive alongside the stamp")

        let movieStamp = await ProvenanceReader.read(fromVideoAt: movie)
        let stamp = try XCTUnwrap(movieStamp, "the Live Photo movie half must carry the provenance stamp")
        XCTAssertEqual(stamp.mode, .capture)
        XCTAssertEqual(stamp.photographerEmail, Self.photographer)
    }

    private static func solidImage() -> CGImage {
        let context = CGContext(
            data: nil,
            width: 32,
            height: 24,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        return context.makeImage()!
    }

    private static func writeTinyMovie(to url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 32,
                AVVideoHeightKey: 24
            ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 32,
                kCVPixelBufferHeightKey as String: 24
            ])
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        for frame in 0..<3 {
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let buffer else {
                throw CocoaError(.fileWriteUnknown)
            }
            XCTAssertTrue(adaptor.append(
                buffer,
                withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }
        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(writer.status, .completed)
        if let error = writer.error { throw error }
    }
}
