import AVFoundation
import CoreMedia
import XCTest
@testable import MyClick

/// The distribution cap is the SINGLE source of truth read by the recording countdown, the publish gate/trim,
/// and the publish validator. These tests prove all three read the same value, plus the pure countdown
/// formatting (including the negative-red branch), the gate decision boundary, and the first-N-seconds trim.
final class StreamDistributionCapTests: XCTestCase {

    // MARK: - One cap, read by validator + countdown + gate

    func test_validator_capsAreSourcedFromTheSingleConstant() {
        // The seal-time validator's caps ARE the single constant — not a second hand-typed copy.
        XCTAssertEqual(StreamVideoWire.maxDurationSeconds, StreamDistributionCap.current.maxDurationSeconds)
        XCTAssertEqual(StreamVideoWire.maxLongEdge, StreamDistributionCap.current.maxLongEdge)
        XCTAssertEqual(StreamVideoWire.maxShortEdge, StreamDistributionCap.current.maxShortEdge)
        XCTAssertEqual(StreamVideoWire.maxEncodedBytes, StreamDistributionCap.current.maxEncodedBytes)
    }

    func test_freeTier_is10s_1080p_16MiB() {
        let cap = StreamDistributionCap.free
        XCTAssertEqual(cap.maxDurationSeconds, 10)
        XCTAssertEqual(cap.maxLongEdge, 1920)
        XCTAssertEqual(cap.maxShortEdge, 1080)
        XCTAssertEqual(cap.maxEncodedBytes, 16_777_216)
        XCTAssertEqual(cap.resolutionBadge, "1080p")
    }

    /// Change the cap in ONE place and both the countdown and the gate move with it — the proof that they read
    /// the same constant rather than each hard-coding "10".
    func test_changingTheCap_movesCountdownAndGateTogether() {
        let tight = StreamDistributionCap(maxDurationSeconds: 5, maxLongEdge: 1920,
                                          maxShortEdge: 1080, maxEncodedBytes: 16_777_216)
        // Countdown hits 0:00 at t=5 under the tight cap, but still shows 0:05 under the free cap.
        XCTAssertEqual(RecordingCountdown.remainingWholeSeconds(elapsed: 5, cap: tight), 0)
        XCTAssertEqual(RecordingCountdown.remainingWholeSeconds(elapsed: 5, cap: .free), 5)
        // A 7 s clip gates under the tight cap but publishes as-is under the free cap.
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: 7, cap: tight), .gateOverDuration)
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: 7, cap: .free), .publishAsIs)
    }

    // MARK: - Countdown formatting (incl. negative-red)

    func test_countdownLabel_positiveZeroAndNegative() {
        XCTAssertEqual(RecordingCountdown.label(remainingWholeSeconds: 10), "0:10")
        XCTAssertEqual(RecordingCountdown.label(remainingWholeSeconds: 1), "0:01")
        XCTAssertEqual(RecordingCountdown.label(remainingWholeSeconds: 0), "0:00")
        XCTAssertEqual(RecordingCountdown.label(remainingWholeSeconds: -3), "-0:03")
        XCTAssertEqual(RecordingCountdown.label(remainingWholeSeconds: -12), "-0:12")
        XCTAssertEqual(RecordingCountdown.label(remainingWholeSeconds: -75), "-1:15")
    }

    func test_countdown_isOverCap_onlyWhenNegative() {
        XCTAssertFalse(RecordingCountdown.isOverCap(remainingWholeSeconds: 1))
        XCTAssertFalse(RecordingCountdown.isOverCap(remainingWholeSeconds: 0)) // 0:00 is still within cap
        XCTAssertTrue(RecordingCountdown.isOverCap(remainingWholeSeconds: -1))
    }

    func test_countdown_tracksElapsedAcrossZero() {
        // 10s cap: 0:10 at start, 0:00 at the cap, then negative.
        XCTAssertEqual(RecordingCountdown.remainingWholeSeconds(elapsed: 0, cap: .free), 10)
        XCTAssertEqual(RecordingCountdown.remainingWholeSeconds(elapsed: 9.9, cap: .free), 1)
        XCTAssertEqual(RecordingCountdown.remainingWholeSeconds(elapsed: 10, cap: .free), 0)
        XCTAssertEqual(RecordingCountdown.remainingWholeSeconds(elapsed: 13.2, cap: .free), -3)
    }

    // MARK: - Gate decision boundary

    func test_gateDecision_boundary() {
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: 8, cap: .free), .publishAsIs)
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: 10, cap: .free), .publishAsIs) // exactly at cap
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: 10.01, cap: .free), .gateOverDuration)
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: 30, cap: .free), .gateOverDuration)
        // Fail-open for an unreadable/zero duration — publish as-is, leaving the validator as the rare fallback.
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: 0, cap: .free), .publishAsIs)
        XCTAssertEqual(StreamPublishGate.decision(videoDurationSeconds: .nan, cap: .free), .publishAsIs)
    }

    // MARK: - Capture resolution fit (pins ≤1080p)

    func test_fittedRecordingDimensions() {
        let cap = StreamDistributionCap.free
        // 4K landscape scales down to fit within 1920x1080.
        let uhd = cap.fittedRecordingDimensions(width: 3840, height: 2160)
        XCTAssertLessThanOrEqual(max(uhd.width, uhd.height), 1920)
        XCTAssertLessThanOrEqual(min(uhd.width, uhd.height), 1080)
        XCTAssertEqual(uhd.width % 2, 0)
        XCTAssertEqual(uhd.height % 2, 0)
        // Already within cap → unchanged (even).
        XCTAssertEqual(cap.fittedRecordingDimensions(width: 1280, height: 720).width, 1280)
        XCTAssertEqual(cap.fittedRecordingDimensions(width: 1280, height: 720).height, 720)
        // Portrait 1080x1920 is within cap (short edge 1080, long edge 1920).
        let portrait = cap.fittedRecordingDimensions(width: 1080, height: 1920)
        XCTAssertEqual(portrait.width, 1080)
        XCTAssertEqual(portrait.height, 1920)
    }

    // MARK: - Honest publish copy (the dishonest "upload didn't finish / Retry" is gone)

    @MainActor
    func test_failurePresentation_overCapVideo_isHonest_notFakeRetry() {
        let over = LightTablePublishModel.failurePresentation(
            for: StreamRelayError.videoOverDistributionCap, destination: "Greenfield 3B", isMyPhotos: false)
        XCTAssertEqual(over.shortSummary, "longer than a Stream allows")
        XCTAssertNotEqual(over.shortSummary, "upload didn't finish")
        XCTAssertFalse(over.message.lowercased().contains("upload didn't finish"))

        // The rare fallback (Live aggregate / unfinished render / still-over-cap) is honest too — never a lie
        // about the connection, and never a Retry that can't succeed.
        let blocked = LightTablePublishModel.failurePresentation(
            for: StoreError.streamVideoPublicationBlocked(UUID()), destination: "Greenfield 3B", isMyPhotos: false)
        XCTAssertEqual(blocked.shortSummary, "can't share this video")
        XCTAssertNotEqual(blocked.shortSummary, "upload didn't finish")
        XCTAssertFalse(blocked.message.lowercased().contains("upload didn't finish"))
        XCTAssertTrue(blocked.message.contains("safe"))
    }

    // MARK: - First-N-seconds trim yields a compliant clip

    func test_trim_overCapClip_yieldsCompliantClip() throws {
        // 11 s at 15 fps = 165 frames → over the 10 s cap. Trimming must bring it under all caps.
        let overCap = try Self.makeSyntheticClip(frames: 165)
        // Sanity: the untrimmed clip is genuinely over-duration.
        XCTAssertThrowsError(try StreamVideoWire.measureAndValidate(movie: overCap)) { error in
            guard case StreamVideoWire.WireError.overDuration = error else {
                return XCTFail("expected the synthetic 11 s clip to be over-duration, got \(error)")
            }
        }
        let trimmed = try StreamVideoTrimmer.trimToDistributionCap(movie: overCap, cap: .free)
        // The trimmed clip passes the seal-time validator: ≤10 s, ≤1080p, ≤16 MiB, avc1.
        let caps = try StreamVideoWire.measureAndValidate(movie: trimmed)
        let seconds = Double(caps.durationTicks) / Double(caps.timescale)
        XCTAssertLessThanOrEqual(seconds, StreamDistributionCap.free.maxDurationSeconds + 0.001)
        XCTAssertLessThanOrEqual(max(caps.width, caps.height), StreamDistributionCap.free.maxLongEdge)
        XCTAssertLessThanOrEqual(min(caps.width, caps.height), StreamDistributionCap.free.maxShortEdge)
        XCTAssertLessThanOrEqual(trimmed.count, StreamDistributionCap.free.maxEncodedBytes)
        XCTAssertEqual(caps.codec, .avc1)
        // It really was cut (fewer presented frames than the 165-frame source).
        XCTAssertLessThan(caps.presentedFrames, 165)
    }

    /// A12 — THE PUBLISH TRIM CARRIES THE SAME DEADLOCK SHAPE, and a mic-on clip is the first thing to reach it.
    ///
    /// The trimmer used to drain the whole video prefix, `markAsFinished()` it, and only then drain audio — both
    /// outputs hanging off ONE reader. `AVAssetWriter` muxes by presentation time and will not let one input run
    /// far ahead of an unfed sibling, so on a two-track clip the video input's `isReadyForMoreMediaData` went false
    /// and stayed false, and the publish sat there until the bounded spin threw. Both legs were dormant only
    /// because the recorder wrote video-only movies; workline AN4 makes a mic-on clip a two-input writer.
    ///
    /// Also pins the thing the interleave must NOT break: both tracks honour the SAME window, anchored on the first
    /// video sample, so a trimmed clip's sound ends where its picture does rather than running past it.
    func test_trim_twoTrackOverCapClip_interleaves_andTrimsBothTracksToTheSameWindow() throws {
        // 11 s at 15 fps with a real AAC track — over the 10 s cap, and long enough to engage back-pressure.
        let overCap = try VideoRenderWorkerTests.makeSyntheticClip(frames: 165, includeAudio: true)
        XCTAssertTrue(try VideoRenderWorkerTests.movieHasAudioTrack(overCap),
                      "test precondition: the fixture must carry an audio track")

        let trimmed = try StreamVideoTrimmer.trimToDistributionCap(movie: overCap, cap: .free)

        let caps = try StreamVideoWire.measureAndValidate(movie: trimmed)
        let seconds = Double(caps.durationTicks) / Double(caps.timescale)
        XCTAssertLessThanOrEqual(seconds, StreamDistributionCap.free.maxDurationSeconds + 0.001)
        XCTAssertTrue(try VideoRenderWorkerTests.movieHasAudioTrack(trimmed),
                      "a mic-on clip must keep its sound through the publish trim")
        // The audio window matches the video window — not the untrimmed 11 s, and not silence.
        let audioSeconds = try VideoRenderWorkerTests.movieAudioDurationSeconds(trimmed)
        XCTAssertLessThanOrEqual(audioSeconds, StreamDistributionCap.free.maxDurationSeconds + 0.25,
                                 "the audio must be trimmed to the same window as the picture, not published whole")
        XCTAssertGreaterThan(audioSeconds, StreamDistributionCap.free.maxDurationSeconds - 1.0,
                             "and it must run the length of the trimmed picture, not stop where a stall did")
    }

    func test_trim_withinCapClip_staysCompliant() throws {
        // 8 s at 15 fps = 120 frames — already within cap. Trimming leaves a still-valid clip.
        let withinCap = try Self.makeSyntheticClip(frames: 120)
        let trimmed = try StreamVideoTrimmer.trimToDistributionCap(movie: withinCap, cap: .free)
        let caps = try StreamVideoWire.measureAndValidate(movie: trimmed)
        let seconds = Double(caps.durationTicks) / Double(caps.timescale)
        XCTAssertLessThanOrEqual(seconds, StreamDistributionCap.free.maxDurationSeconds + 0.001)
    }

    // MARK: - Synthetic H.264 clip (mirrors VideoRenderWorkerTests.makeSyntheticClip)

    /// Write a short real `.mov` — `frames` H.264 frames at 15 fps, each a solid backdrop — and return its
    /// bytes. Skips (rather than fails) if the host has no usable H.264 encoder (headless CI runner).
    static func makeSyntheticClip(frames: Int, size: CGSize = CGSize(width: 128, height: 96)) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dcap-synth-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }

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
            guard let pool = adaptor.pixelBufferPool else { throw XCTSkip("no pixel buffer pool on this host") }
            var pb: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buffer = pb else {
                throw NSError(domain: "dcap-synth", code: 2)
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer),
               let ctx = CGContext(data: base, width: Int(size.width), height: Int(size.height),
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                       | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.setFillColor(gray: 0.35, alpha: 1)
                ctx.fill(CGRect(origin: .zero, size: size))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "dcap-synth", code: 3) }
        return try Data(contentsOf: url)
    }
}
