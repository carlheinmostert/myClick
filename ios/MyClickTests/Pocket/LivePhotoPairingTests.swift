import AVFoundation
import CoreGraphics
import ImageIO
import XCTest
@testable import MyClick

final class LivePhotoPairingTests: XCTestCase {
    func test_previewMaterial_protectsResourcesAndCleanupRemovesThem() throws {
        let sourceDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-preview-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceDirectory) }
        let sourceMovie = sourceDirectory.appendingPathComponent("source.mov")
        try Self.writeTinyMovie(to: sourceMovie)

        let material = try LivePhotoPreviewMaterial.make(
            obscuredStill: Self.solidImage(),
            obscuredMovie: Data(contentsOf: sourceMovie),
            keyPhotoTimeSeconds: 0
        )
        let directory = material.directoryURL
        XCTAssertEqual(material.resourceURLs.count, 2)
        XCTAssertTrue(material.resourceURLs.allSatisfy {
            FileManager.default.fileExists(atPath: $0.path)
        })
        for resource in material.resourceURLs {
            let attributes = try FileManager.default.attributesOfItem(atPath: resource.path)
            XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
        }
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup,
                       true)

        material.cleanup()

        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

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
