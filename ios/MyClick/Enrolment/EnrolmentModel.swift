import SwiftUI
import AVFoundation
import CoreGraphics
import UIKit
import RecognitionKit

/// The six guided enrolment poses, in capture order.
enum EnrolmentPose: Int, CaseIterable, Identifiable {
    case straight, left, right, up, down, smile
    var id: Int { rawValue }

    var instruction: String {
        switch self {
        case .straight: return "Look straight at the camera"
        case .left:     return "Slowly turn your head LEFT"
        case .right:    return "Slowly turn your head RIGHT"
        case .up:       return "Tip your head UP"
        case .down:     return "Tip your head DOWN"
        case .smile:    return "Look straight and smile"
        }
    }

    var iconName: String {
        switch self {
        case .straight: return "face.smiling"
        case .left:     return "arrow.left"
        case .right:    return "arrow.right"
        case .up:       return "arrow.up"
        case .down:     return "arrow.down"
        case .smile:    return "face.smiling.inverse"
        }
    }
}

/// Which camera the live preview / capture is pointed at, framed by intent rather than by hardware
/// position. "Myself" is the front (selfie) camera; "In front of me" is the rear camera.
enum Facing {
    case myself    // front / selfie
    case inFront   // rear

    var position: AVCaptureDevice.Position {
        switch self {
        case .myself:  return .front
        case .inFront: return .back
        }
    }
}

/// Where the camera is in its lifecycle, so the view can show a live preview, a "starting" placeholder,
/// or a loud "access needed" / "no camera" state — never an eternal silent spinner.
enum CameraAccessState: Equatable {
    case starting          // permission resolved (or being resolved); waiting on the first frame
    case running           // session up and delivering frames
    case denied            // user denied / restricted — show message + open-Settings button
    case noInput           // session came up with no usable video input (fail loud)
}

/// Guided enrolment: prompts one pose at a time, auto-captures a template when the head pose
/// matches and is held briefly, buzzes, and advances. Captures one embedding per pose so a
/// single pose can be redone. Not @MainActor; @Published mutations are dispatched to main.
final class EnrolmentModel: NSObject, ObservableObject {
    @Published var name: String = ""
    @Published var previewImage: CGImage?
    @Published private(set) var currentPose: EnrolmentPose = .straight
    @Published private(set) var captured: Set<EnrolmentPose> = []
    @Published private(set) var cameraIsFront: Bool = true
    /// Has the user armed capture? Until this flips true via `start()`, the camera runs and feeds the
    /// live preview but NO biometric processing happens — frames are display-only. Arming is the
    /// deliberate, consented step that begins face detection / cropping / embedding.
    @Published private(set) var isCapturing: Bool = false
    /// Backwards-compatible alias the view switches on for the armed (six-pose) UI. Mirrors `isCapturing`.
    var hasStarted: Bool { isCapturing }
    /// The camera the user picked. nil until they choose, which is what keeps Start disabled. The live
    /// preview defaults to the front camera regardless, so the backdrop is live before a choice is made.
    @Published private(set) var selectedCamera: Facing?
    /// Camera lifecycle for the viewport (preview / starting / denied / no-input). Drives a loud error
    /// state instead of a forever-spinner when access is denied or no input attaches.
    @Published private(set) var cameraState: CameraAccessState = .starting

    // MARK: - TEMP capture diagnostics (build 72) — observability ONLY, no behavior change.
    // These mirror, from inside offer(), which gate the capture loop is sitting at on this device,
    // so the no-first-pose bug can be localised on hardware. Remove once the cause is found (Refs #42).
    // Throttled to ~every 6th frame plus state-changes of interest to avoid 60fps main-thread churn.
    @Published private(set) var dbgFrames: Int = 0          // total frames offered (post-arm)
    @Published private(set) var dbgDetect: String = "-"     // "threw" / "0 faces" / "N faces" / "1 face" / "1 face (pose nil)"
    @Published private(set) var dbgYaw: Double? = nil        // faces[0].yaw when exactly one face, else nil
    @Published private(set) var dbgPitch: Double? = nil      // faces[0].pitch when exactly one face, else nil
    @Published private(set) var dbgTarget: String = "-"      // current workingPose name
    @Published private(set) var dbgMatched: Bool = false     // matches(...) for the current target
    @Published private(set) var dbgFront: Bool = true        // cameraIsFront passed in
    @Published private(set) var dbgHold: Int = 0             // current holdCount
    let dbgHoldReq: Int                                      // holdFramesRequired, surfaced for the readout
    @Published private(set) var dbgCrop: String = "-"        // "-" until held; then "ok"/"nil"
    @Published private(set) var dbgEmbed: String = "-"       // "-" until crop ok; then "ok"/"nil"
    @Published private(set) var dbgLastCapture: String = "none"  // "<pose> @<frame>" on each capture

    /// When recapturing an existing person, the id and name are fixed up front and the finished person
    /// reuses this id so the roster overwrites in place rather than creating a duplicate. nil for a
    /// brand-new enrolment.
    let existingID: UUID?
    var isRecapture: Bool { existingID != nil }

    let camera: CameraSession
    private let pipeline: RecognitionPipeline
    private let haptic = UINotificationFeedbackGenerator()

    // Canonical state guarded by `lock` (touched from the camera background queue + UI).
    private let lock = NSLock()
    private var templates: [EnrolmentPose: Embedding] = [:]
    private var workingPose: EnrolmentPose = .straight
    private var holdCount = 0
    private let holdFramesRequired = 4   // debounce: ignore blurry mid-movement frames

    /// - Parameters:
    ///   - existingID: pass an existing person's id to run enrolment in *recapture* mode — the finished
    ///     person keeps this id (and the supplied `name`) so the roster replaces their templates in place.
    ///   - name: a fixed starting name. nil mints a fresh "Member XXXX" default (new enrolment).
    init(pipeline: RecognitionPipeline, existingID: UUID? = nil, name: String? = nil) {
        self.pipeline = pipeline
        self.existingID = existingID
        self.camera = CameraSession(position: .front)   // selfie by default; flip for others
        self.dbgHoldReq = holdFramesRequired            // TEMP diag (b72): surface the hold threshold to the readout
        super.init()
        camera.delegate = self
        self.name = name ?? Self.defaultName()
    }

    /// A unique-ish default label so a just-created, un-renamed person is still distinguishable.
    /// The roster keys on a UUID, not the name, so this is for clarity, not key uniqueness.
    static func defaultName() -> String {
        "Member " + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(4).uppercased()
    }

    /// Clear all captured poses and start a fresh person with a new default name. Camera keeps running.
    /// In recapture mode the name is fixed to the existing person, so it is preserved, not regenerated.
    func reset() {
        lock.lock()
        templates.removeAll()
        workingPose = .straight
        holdCount = 0
        lock.unlock()
        captured = []
        currentPose = .straight
        // Disarm: chaining into the next person returns to the pre-Start gate (camera choice + Start),
        // so beginning biometric capture for the new person is again a deliberate, consented action.
        // The camera keeps running for the live preview; the chosen camera is preserved.
        isCapturing = false
        if !isRecapture { name = Self.defaultName() }
    }

    static let allPoses = EnrolmentPose.allCases

    static func isComplete(capturedCount: Int) -> Bool { capturedCount >= allPoses.count }

    /// Whether the live head pose satisfies a target pose. The front camera is mirrored, which
    /// flips apparent left/right, so we negate yaw for the front camera. Signs/thresholds are
    /// tuned on device (flip a single comparison if "left" triggers on a right turn, etc.).
    static func matches(_ pose: EnrolmentPose, yaw: Double, pitch: Double, cameraIsFront: Bool,
                        center: Double = 0.12, turn: Double = 0.22, nod: Double = 0.16,
                        smileCenter: Double = 0.30) -> Bool {
        // Tuned on device: front (mirrored) and rear cameras are mirror-opposite in yaw, and
        // the reported pitch reads inverted, so negate it for both.
        let y = cameraIsFront ? yaw : -yaw
        let p = -pitch
        switch pose {
        case .straight: return abs(y) < center && abs(p) < center
        case .smile:    return abs(y) < smileCenter && abs(p) < smileCenter   // lenient: smile shifts pose; not verified
        case .left:  return y < -turn
        case .right: return y >  turn
        case .up:    return p >  nod
        case .down:  return p < -nod
        }
    }

    /// Power the camera on for PREVIEW ONLY, with an explicit permission check. Call this from the
    /// enrolment screen's `.onAppear`/`.task`. The session runs and feeds `previewImage`, but no
    /// biometric processing happens until `start()` arms it. Fails loud on denial (no silent spinner).
    @MainActor
    func powerOnCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            beginPreview()
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            if granted {
                beginPreview()
            } else {
                cameraState = .denied
            }
        case .denied, .restricted:
            cameraState = .denied
        @unknown default:
            cameraState = .denied
        }
    }

    /// Configure + start the session for live preview. Assumes permission is granted. Idempotent at the
    /// CameraSession layer (start() guards on isRunning); the configure call seeds orientation + inputs.
    @MainActor
    private func beginPreview() {
        cameraState = .starting
        haptic.prepare()
        camera.configure()
        camera.start()
        // If the input never attached, the delegate's didFailInput flips us to .noInput; otherwise the
        // first frame flips us to .running.
        if !camera.hasInput { cameraState = .noInput }
    }

    /// Arm capture: this is the Start button action. The camera is ALREADY running (from powerOnCamera);
    /// this only flips on biometric processing in `offer()`. Idempotent and gated on a camera choice.
    func start() {
        guard !isCapturing, selectedCamera != nil else { return }
        isCapturing = true
    }
    func stop() { camera.stop() }

    /// Point the live preview at a specific camera (the selector taps), and record the choice so Start
    /// can enable. Switches only if the requested side differs from the current one.
    func selectCamera(_ facing: Facing) {
        selectedCamera = facing
        camera.select(position: facing.position)
        // camera.position updates on the camera queue; mirror it for the UI/label.
        DispatchQueue.main.async { self.cameraIsFront = (facing.position == .front) }
    }

    func flipCamera() {
        camera.switchCamera()
        // camera.position updates on the camera queue; mirror it for the UI/label.
        DispatchQueue.main.async {
            self.cameraIsFront = (self.camera.position == .front)
            self.selectedCamera = self.cameraIsFront ? .myself : .inFront
        }
    }

    /// Re-capture a single pose: clear it and make it the current target.
    func redo(_ pose: EnrolmentPose) {
        lock.lock()
        templates[pose] = nil
        workingPose = pose
        holdCount = 0
        let capturedNow = Set(templates.keys)
        lock.unlock()
        captured = capturedNow
        currentPose = pose
    }

    func finishedPerson() -> EnrolledPerson? {
        lock.lock(); let t = templates; lock.unlock()
        guard Self.isComplete(capturedCount: t.count), !name.isEmpty else { return nil }
        let ordered = Self.allPoses.compactMap { t[$0] }
        // Recapture keeps the existing id so the roster overwrites in place; a new enrolment mints one.
        if let id = existingID {
            return EnrolledPerson(id: id, name: name, templates: ordered)
        }
        return EnrolledPerson(name: name, templates: ordered)
    }

    /// Called per live frame on the camera background queue.
    private func offer(frame: CGImage, cameraIsFront: Bool) {
        // ALWAYS update the preview so the live viewport shows in both states (pre-Start and armed),
        // and mark the camera running on the first frame so the view leaves the "starting" placeholder.
        DispatchQueue.main.async {
            self.previewImage = frame
            if self.cameraState != .running { self.cameraState = .running }
        }

        // Privacy invariant: NO Vision detection, pose check, alignment crop, or embedding until the
        // user has armed capture. Before Start, frames are display-only — nothing is detected or stored.
        guard isCapturing else { return }

        // TEMP diag (b72): count every armed frame. Behavior-neutral; just a local counter we snapshot.
        dbgState.frames += 1
        dbgState.front = cameraIsFront

        lock.lock(); let target = workingPose; let done = templates.count >= Self.allPoses.count; lock.unlock()
        dbgState.target = String(describing: target)
        guard !done else { return }

        // The capture chain below is byte-for-byte equivalent to the original combined guards: the
        // detect/count/pose-nil guard is broken into three explicit steps ONLY to record which sub-case
        // fails (the diagnostic). Every reset (holdCount = 0), every early return, and the capture/advance
        // path are preserved exactly. detected[0] replaces the old faces[0] 1:1.
        let detected: [FaceBox]
        do {
            detected = try pipeline.detectFaces(in: frame)
        } catch {
            lock.lock(); holdCount = 0; lock.unlock()   // (matches the old `try?` failure -> reset hold path)
            dbgState.detect = "threw"; dbgState.yaw = nil; dbgState.pitch = nil
            dbgState.matched = false; dbgState.hold = 0; dbgState.crop = "-"; dbgState.embed = "-"
            publishDebug()   // throttled; a detect-status change forces a publish inside publishDebug
            return
        }
        guard detected.count == 1 else {
            lock.lock(); holdCount = 0; lock.unlock()   // no single face -> reset hold
            dbgState.detect = detected.isEmpty ? "0 faces" : "\(detected.count) faces"
            dbgState.yaw = nil; dbgState.pitch = nil
            dbgState.matched = false; dbgState.hold = 0; dbgState.crop = "-"; dbgState.embed = "-"
            publishDebug()
            return
        }
        guard let yaw = detected[0].yaw, let pitch = detected[0].pitch else {
            lock.lock(); holdCount = 0; lock.unlock()   // single face but no pose -> reset hold
            dbgState.detect = "1 face (pose nil)"; dbgState.yaw = nil; dbgState.pitch = nil
            dbgState.matched = false; dbgState.hold = 0; dbgState.crop = "-"; dbgState.embed = "-"
            publishDebug()
            return
        }

        let matched = Self.matches(target, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront)
        dbgState.detect = "1 face"; dbgState.yaw = yaw; dbgState.pitch = pitch; dbgState.matched = matched

        guard matched else {
            lock.lock(); holdCount = 0; lock.unlock()
            dbgState.hold = 0; dbgState.crop = "-"; dbgState.embed = "-"
            publishDebug()
            return
        }

        lock.lock(); holdCount += 1; let liveHold = holdCount; let ready = holdCount >= holdFramesRequired; lock.unlock()
        dbgState.hold = liveHold
        // Enrol via the SAME standardise + landmark-align crop the recognition kernel uses
        // (FaceAlignment), so the stored template and the probe at capture time live in one
        // canonical space and are directly comparable (issue #44). Was a bare rect crop.
        let crop = ready ? FaceAlignment.alignedCrop(frame, detected[0]) : nil
        dbgState.crop = !ready ? "-" : (crop == nil ? "nil" : "ok")
        guard ready, let crop, let embedding = try? pipeline.embed(face: crop) else {
            // embed nil only reachable when ready+crop both ok; reflect that in the readout.
            dbgState.embed = (ready && crop != nil) ? "nil" : "-"
            publishDebug()
            return
        }
        dbgState.embed = "ok"

        lock.lock()
        templates[target] = embedding
        holdCount = 0
        workingPose = Self.allPoses.first { templates[$0] == nil } ?? target
        let capturedNow = Set(templates.keys)
        let nextPose = workingPose
        lock.unlock()

        dbgState.lastCapture = "\(String(describing: target)) @\(dbgState.frames)"
        dbgState.hold = 0
        publishDebug(changed: true)   // a capture is always a state-change of interest

        DispatchQueue.main.async {
            self.captured = capturedNow
            self.currentPose = nextPose
            self.haptic.notificationOccurred(.success)   // buzz: this pose was captured
        }
    }

    // MARK: - TEMP capture diagnostics plumbing (build 72)

    /// Local (camera-queue) snapshot of the diagnostic counters. Written only from `offer()` on the
    /// camera background queue, then copied to the @Published mirrors on the main queue via publishDebug.
    /// Keeping it off the lock is fine: it is observability, never a capture-decision input.
    private struct DebugSnapshot {
        var frames = 0
        var detect = "-"
        var yaw: Double? = nil
        var pitch: Double? = nil
        var target = "-"
        var matched = false
        var front = true
        var hold = 0
        var crop = "-"
        var embed = "-"
        var lastCapture = "none"
    }
    private var dbgState = DebugSnapshot()
    /// Remembered to fire a publish whenever the detect-status string changes (a state-change of interest).
    private var lastPublishedDetect = "-"

    /// Push the current diagnostic snapshot to the @Published mirrors on the main thread. Throttled:
    /// publishes on roughly every 6th frame, plus always when `changed` is true (a capture or a
    /// detect-status change) so meaningful transitions are never dropped by the throttle.
    private func publishDebug(changed: Bool = false) {
        let detectChanged = (dbgState.detect != lastPublishedDetect)
        guard changed || detectChanged || dbgState.frames % 6 == 0 else { return }
        lastPublishedDetect = dbgState.detect
        let s = dbgState
        DispatchQueue.main.async {
            self.dbgFrames = s.frames
            self.dbgDetect = s.detect
            self.dbgYaw = s.yaw
            self.dbgPitch = s.pitch
            self.dbgTarget = s.target
            self.dbgMatched = s.matched
            self.dbgFront = s.front
            self.dbgHold = s.hold
            self.dbgCrop = s.crop
            self.dbgEmbed = s.embed
            self.dbgLastCapture = s.lastCapture
        }
    }
}

extension EnrolmentModel: CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // s.position is updated on this same camera queue, so reading it here is consistent.
        offer(frame: frame, cameraIsFront: s.position == .front)
    }

    func cameraSessionDidFailInput(_ s: CameraSession) {
        // No usable video input attached — show the loud "no camera" state, never an eternal spinner.
        DispatchQueue.main.async { self.cameraState = .noInput }
    }
}
