import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import VideoToolbox

enum MOVFixtureGenerator {
    struct PreparedFixture: Codable, Equatable {
        let boundaryCaseID: String
        let naturalEncodedBytes: Int
        let exactEncodedBytes: Int
        let paddingBytes: Int
        let url: URL
    }

    static func prepare(
        plan: WholeMOVPlan,
        workspace: CustodyWorkspace
    ) throws -> [PreparedFixture] {
        var prepared: [PreparedFixture] = []
        for profile in plan.profiles {
            let naturalURL = workspace.fixtures
                .appendingPathComponent(profile.id)
                .appendingPathExtension("natural.mov")
            if !FileManager.default.fileExists(atPath: naturalURL.path) {
                try writeSyntheticMOV(profile: profile, to: naturalURL)
                try workspace.hardenFixture(naturalURL)
            }
            let naturalBytes = try fileSize(naturalURL)
            try validateMOV(naturalURL, profile: profile)

            for delta in plan.boundaryDeltasBytes {
                let boundary = WholeMOVPlan.BoundaryCase(profile: profile, deltaBytes: delta)
                let output = workspace.fixtureURL(caseID: boundary.id)
                if FileManager.default.fileExists(atPath: output.path),
                   try fileSize(output) == boundary.encodedBytes {
                    try workspace.hardenFixture(output)
                } else {
                    if FileManager.default.fileExists(atPath: output.path) {
                        try FileManager.default.removeItem(at: output)
                    }
                    try MOVBoundaryPadder.copy(
                        validMOV: naturalURL,
                        to: output,
                        exactByteCount: boundary.encodedBytes
                    )
                    try workspace.hardenFixture(output)
                }
                try validateMOV(output, profile: profile)
                prepared.append(
                    PreparedFixture(
                        boundaryCaseID: boundary.id,
                        naturalEncodedBytes: naturalBytes,
                        exactEncodedBytes: try fileSize(output),
                        paddingBytes: boundary.encodedBytes - naturalBytes,
                        url: output
                    )
                )
            }
        }
        return prepared
    }

    static func writeSyntheticMOV(
        profile: WholeMOVPlan.Profile,
        to url: URL
    ) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let codec: AVVideoCodecType
        let profileConstant: String
        switch profile.codec {
        case "h264":
            codec = .h264
            profileConstant = AVVideoProfileLevelH264HighAutoLevel
        case "hevc":
            codec = .hevc
            profileConstant = kVTProfileLevel_HEVC_Main_AutoLevel as String
        default:
            throw MeasurementError.unsupportedCodec(profile.codec)
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: profile.averageBitRate,
            AVVideoExpectedSourceFrameRateKey: profile.frameRate,
            AVVideoMaxKeyFrameIntervalKey: profile.frameRate * 2,
            AVVideoProfileLevelKey: profileConstant
        ]
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: profile.width,
            AVVideoHeightKey: profile.height,
            AVVideoCompressionPropertiesKey: compression
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: profile.width,
                kCVPixelBufferHeightKey as String: profile.height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )
        guard writer.canAdd(input) else {
            throw MeasurementError.fixtureGeneration("AVAssetWriter cannot add \(profile.codec) input")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw MeasurementError.fixtureGeneration(
                writer.error.map(String.init(describing:)) ?? "startWriting returned false"
            )
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else {
            throw MeasurementError.fixtureGeneration("pixel-buffer pool is unavailable")
        }
        for frame in 0..<profile.presentedFrameCount {
            let readyDeadline = Date().addingTimeInterval(30)
            while !input.isReadyForMoreMediaData {
                if Date() >= readyDeadline {
                    writer.cancelWriting()
                    throw MeasurementError.fixtureGeneration("writer backpressure exceeded 30 seconds")
                }
                Thread.sleep(forTimeInterval: 0.001)
            }

            var optionalBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &optionalBuffer) == kCVReturnSuccess,
                  let buffer = optionalBuffer else {
                writer.cancelWriting()
                throw MeasurementError.fixtureGeneration("could not allocate frame \(frame)")
            }
            paint(buffer: buffer, frame: frame)
            let pts = CMTime(value: CMTimeValue(frame), timescale: profile.timescale)
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                writer.cancelWriting()
                throw MeasurementError.fixtureGeneration(
                    writer.error.map(String.init(describing:)) ?? "append failed at frame \(frame)"
                )
            }
        }

        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        guard finished.wait(timeout: .now() + 300) == .success else {
            writer.cancelWriting()
            throw MeasurementError.fixtureGeneration("finishWriting exceeded 300-second harness ceiling")
        }
        guard writer.status == .completed else {
            throw MeasurementError.fixtureGeneration(
                writer.error.map(String.init(describing:)) ?? "writer did not complete"
            )
        }
    }

    static func validateMOV(_ url: URL, profile: WholeMOVPlan.Profile) throws {
        let asset = AVURLAsset(url: url)
        guard asset.isPlayable,
              let track = asset.tracks(withMediaType: .video).first else {
            throw MeasurementError.fixtureGeneration("\(url.lastPathComponent) is not a playable MOV")
        }
        let transformed = track.naturalSize.applying(track.preferredTransform)
        let width = Int(abs(transformed.width).rounded())
        let height = Int(abs(transformed.height).rounded())
        guard width == profile.width, height == profile.height else {
            throw MeasurementError.fixtureGeneration(
                "metadata mismatch: expected \(profile.width)x\(profile.height), got \(width)x\(height)"
            )
        }
        let durationSeconds = CMTimeGetSeconds(asset.duration)
        let tolerance = 1.0 / Double(max(profile.frameRate, 1))
        guard durationSeconds.isFinite,
              abs(durationSeconds - profile.durationSeconds) <= tolerance else {
            throw MeasurementError.fixtureGeneration(
                "duration mismatch: expected \(profile.durationSeconds), got \(durationSeconds)"
            )
        }
    }

    static func fileSize(_ url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        return values.fileSize ?? 0
    }

    private static func paint(buffer: CVPixelBuffer, frame: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

        let background = UInt8(36 + (frame % 31))
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
            memset(row, Int32(background), bytesPerRow)
            if y % max(height / 12, 1) == frame % max(height / 12, 1) {
                memset(row, Int32(180 + (frame % 60)), min(bytesPerRow, width * 4))
            }
        }

        let movingX = (frame * 13) % max(width, 1)
        let barWidth = min(max(width / 20, 2), width - movingX)
        guard barWidth > 0 else { return }
        for y in stride(from: 0, to: height, by: max(height / 64, 1)) {
            let row = base.advanced(by: y * bytesPerRow + movingX * 4)
            memset(row, 0xD0, barWidth * 4)
        }
    }
}

enum MOVBoundaryPadder {
    static func copy(validMOV source: URL, to destination: URL, exactByteCount: Int) throws {
        let natural = try MOVFixtureGenerator.fileSize(source)
        guard exactByteCount >= natural else {
            throw MeasurementError.fixtureTooLarge(natural: natural, target: exactByteCount)
        }
        let padding = exactByteCount - natural
        if padding > 0 && padding < 8 {
            throw MeasurementError.invalidMOVPadding(padding)
        }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer {
            try? input.close()
            try? output.close()
        }
        while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }

        if padding > 0 {
            guard padding <= Int(UInt32.max) else {
                throw MeasurementError.invalidMOVPadding(padding)
            }
            var atomSize = UInt32(padding).bigEndian
            var header = Data(bytes: &atomSize, count: MemoryLayout<UInt32>.size)
            header.append(contentsOf: [0x66, 0x72, 0x65, 0x65])
            try output.write(contentsOf: header)

            var remaining = padding - 8
            let zeros = Data(count: min(1_048_576, max(remaining, 1)))
            while remaining > 0 {
                let count = min(remaining, zeros.count)
                try output.write(contentsOf: zeros.prefix(count))
                remaining -= count
            }
        }
        try output.synchronize()
        let actual = try MOVFixtureGenerator.fileSize(destination)
        guard actual == exactByteCount else {
            throw MeasurementError.fixtureGeneration(
                "exact-size copy expected \(exactByteCount) bytes, wrote \(actual)"
            )
        }
    }
}
