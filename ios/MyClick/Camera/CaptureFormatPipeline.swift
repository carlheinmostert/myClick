// MyClick/Camera/CaptureFormatPipeline.swift
//
// AVFoundation mapping for Camera Format — session presets, photo prioritization,
// video capability probes, and the recording profile handed to VideoSampleRecorder.
// Keeps CaptureFormatSettings free of AV imports for UI / unit tests.

import AVFoundation
import CoreGraphics
import Foundation

/// Snapshot of Format values the capture session applies. Value type so the camera queue
/// can freeze a copy at reconfigure / recording-start without touching UI state.
struct CaptureFormatSessionConfig: Equatable, Sendable {
    var mode: CaptureMode
    var aspect: CaptureAspectRatio
    var photoQuality: PhotoCaptureQuality
    var videoQuality: VideoCaptureQuality

    /// Active video fidelity for the next clip. Live uses the fixed under-the-hood default.
    var recordingVideoQuality: VideoCaptureQuality {
        mode == .live ? .livePhotoMovieDefault : videoQuality
    }

    static func fromStored(mode: CaptureMode, defaults: UserDefaults = .standard) -> CaptureFormatSessionConfig {
        CaptureFormatSessionConfig(
            mode: mode,
            aspect: CaptureFormatSettings.storedAspect(for: mode, defaults: defaults),
            photoQuality: CaptureFormatSettings.storedPhotoQuality(defaults: defaults),
            videoQuality: CaptureFormatSettings.storedVideoQuality(defaults: defaults))
    }
}

/// Pure AV mapping + capability helpers for Format (unit-testable without a live session).
enum CaptureFormatPipeline {

    /// Preferred session preset for Video mode at the given quality. Photo / Live stay on `.photo`.
    static func preferredSessionPreset(mode: CaptureMode,
                                       videoQuality: VideoCaptureQuality) -> AVCaptureSession.Preset {
        guard mode == .video else { return .photo }
        switch videoQuality {
        case .good, .better: return .hd1920x1080
        case .best: return .hd4K3840x2160
        }
    }

    /// Photo-output quality ceiling for Standard / High.
    static func maxPhotoQualityPrioritization(
        _ quality: PhotoCaptureQuality
    ) -> AVCapturePhotoOutput.QualityPrioritization {
        switch quality {
        case .standard: return .speed
        case .high: return .quality
        }
    }

    /// Per-capture prioritization. Must not exceed the output ceiling.
    static func photoQualityPrioritization(
        _ quality: PhotoCaptureQuality
    ) -> AVCapturePhotoOutput.QualityPrioritization {
        maxPhotoQualityPrioritization(quality)
    }

    /// Whether `device` can deliver `quality` (resolution × frame rate). Good is always true when a
    /// device exists — the session falls back to `.photo` if `.hd1920x1080` is refused.
    static func isVideoQualityDeliverable(_ quality: VideoCaptureQuality,
                                          on device: AVCaptureDevice?) -> Bool {
        guard let device else {
            // Camera-less host / simulator: expose all chips so UI + persistence can be exercised;
            // the recorder no-ops without hardware.
            return true
        }
        switch quality {
        case .good:
            return true
        case .better:
            return device.formats.contains { formatSupports($0, width: 1920, height: 1080, fps: 60) }
        case .best:
            return device.formats.contains { formatSupports($0, width: 3840, height: 2160, fps: 30) }
        }
    }

    /// Probe Better / Best availability for the active camera.
    static func videoAvailability(on device: AVCaptureDevice?) -> (better: Bool, best: Bool) {
        (isVideoQualityDeliverable(.better, on: device),
         isVideoQualityDeliverable(.best, on: device))
    }

    /// Still pixel count for photo quality MB labels. Prefers the photo output’s
    /// `maxPhotoDimensions`; otherwise the largest entry on the active format’s
    /// `supportedMaxPhotoDimensions`.
    static func maxStillPixelCount(from photoOutput: AVCapturePhotoOutput,
                                   device: AVCaptureDevice?) -> Int? {
        let dims = photoOutput.maxPhotoDimensions
        let fromMax = Int(dims.width) * Int(dims.height)
        if fromMax > 0 { return fromMax }
        guard let device else { return nil }
        let supported = device.activeFormat.supportedMaxPhotoDimensions
        var best = 0
        for dim in supported {
            let count = Int(dim.width) * Int(dim.height)
            if count > best { best = count }
        }
        return best > 0 ? best : nil
    }

    // MARK: - Private

    private static func formatSupports(_ format: AVCaptureDevice.Format,
                                       width: Int, height: Int, fps: Int) -> Bool {
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let longEnough = Int(max(dims.width, dims.height)) >= max(width, height)
        let shortEnough = Int(min(dims.width, dims.height)) >= min(width, height)
        guard longEnough, shortEnough else { return false }
        let minFPS = format.videoSupportedFrameRateRanges.contains { range in
            range.minFrameRate <= Double(fps) + 0.01 && range.maxFrameRate >= Double(fps) - 0.01
        }
        return minFPS
    }
}

/// Frozen recording instructions for `VideoSampleRecorder` (aspect crop + quality ceiling).
struct VideoRecordingFormat: Equatable, Sendable {
    var aspect: CaptureAspectRatio
    var maxLongEdge: Int
    var maxShortEdge: Int

    static func make(aspect: CaptureAspectRatio, quality: VideoCaptureQuality) -> VideoRecordingFormat {
        VideoRecordingFormat(
            aspect: aspect,
            maxLongEdge: max(quality.targetWidth, quality.targetHeight),
            maxShortEdge: min(quality.targetWidth, quality.targetHeight))
    }
}
