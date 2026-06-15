import QuartzCore

/// THE ONE PLACE the live viewfinder decides whether a given preview frame should run a (heavy) detection pass.
///
/// WHY a shared gate. The live overlay's recognition work — a Vision detect (two passes) + a per-face
/// MobileFaceNet embed + the match — is the dominant continuous GPU/Neural-Engine cost in the viewfinder, and it
/// does NOT need to run on every preview frame: the on-screen "trust display" markers and the live stranger-blur
/// are perfectly legible refreshing several times a second, not 18 times. Decoupling detection from the preview
/// frame rate is the core of the build-417 `cpu_resource` fix. Both the live viewfinder (`ViewfinderModel`) and the
/// device load probe (`CameraLoadProbe`) drive detection through THIS gate, so the probe measures exactly the
/// cadence the app runs — there is no second copy of the throttle to drift.
///
/// The gate is a pure time-since-last decision; it holds no image data and makes no privacy decision. It is
/// confined to the camera background (serial) queue by its callers, so it needs no internal locking.
///
/// `minInterval == 0` makes it admit EVERY frame (the pre-throttle behaviour), which is how the baseline build
/// measures the every-frame cost. The shipped viewfinder constructs it with `liveDetectionInterval` so detection
/// runs at the throttled cadence; preview frames in between are displayed with the last detection's results.
struct LiveDetectionCadence {
    /// Minimum wall-clock seconds between two detection passes. `1.0 / fps`. `0` admits every frame.
    let minInterval: CFTimeInterval
    /// The wall-clock time of the last admitted detection. `nil` until the first frame, so the FIRST frame always
    /// detects (the viewfinder must show a decided, fail-closed frame immediately — never an undetected one).
    private var lastDetection: CFTimeInterval?

    /// Default cadence admits every frame (`minInterval == 0`); callers pass `liveDetectionInterval` to throttle.
    init(minInterval: CFTimeInterval = 0) {
        self.minInterval = minInterval
    }

    /// Returns true if `now` is at least `minInterval` past the last admitted detection (or this is the first
    /// frame), and records `now` as the new last-detection time when it admits. Mutating: the caller holds the gate
    /// as a `var` on the camera queue.
    mutating func shouldDetect(at now: CFTimeInterval) -> Bool {
        if let last = lastDetection, now - last < minInterval { return false }
        lastDetection = now
        return true
    }
}
