import SwiftUI
import AVFoundation
import CoreGraphics
import UIKit
import RecognitionKit

/// The six guided enrolment poses, in capture order.
enum EnrolmentPose: Int, CaseIterable, Identifiable {
    case straight, left, right, up, down, smile
    var id: Int { rawValue }

    /// The pose label stored on a `QualityCapture` (e.g. "straight", "left"). Derived from the case
    /// name so it stays in lockstep with the enum.
    var name: String { String(describing: self) }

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

/// Guided enrolment: prompts one pose at a time, instruments the live frame with a quality score and
/// real-time guidance, and captures a template only when the operator taps the shutter (`captureNow`).
/// Captures one embedding per pose so a single pose can be redone. Not @MainActor; @Published mutations
/// are dispatched to main.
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

    // MARK: Capture-quality instrumentation (Refs #42)

    /// Live headline composite quality (`poseQuality * imageQuality`, 0..1) for the current frame, recomputed
    /// on a throttle while the operator holds a pose. The number that climbs as the shot improves AND the head
    /// pose nears the target. nil before the first throttled score. Display-only — never feeds a capture decision.
    @Published private(set) var liveScore: Double?

    /// Real-time, plain-English guidance for the operator, recomputed on the same throttle as `liveScore`
    /// from the detected face + sub-signals (rules in the throttled block of `offer()`). One hint at a
    /// time, first failing condition wins; settles to "Looks good - tap to capture" when the frame is ready.
    /// Display-only — guidance never auto-fires the shutter (the operator taps `captureNow`). nil before the
    /// first throttled pass and whenever capture is disarmed.
    @Published private(set) var liveHint: String?

    /// The frozen frame awaiting an Accept/Retake decision. This is the ONLY place a captured frame is held,
    /// in memory only, and it MUST be set to nil on accept, retake, reset, and any teardown — the frame is
    /// never written to disk or Photos (the load-bearing privacy invariant, ADR-0004).
    @Published private(set) var pendingSnapshot: CGImage?
    /// The authoritative headline score of the frozen `pendingSnapshot`, shown next to it on the review gate.
    @Published private(set) var pendingScore: Double?

    /// Set-level representativeness over the COMMITTED captures, recomputed on every accept (and cleared on
    /// reset). Instruments only — Phase 1 acts on none of them (capture-quality design §7).
    @Published private(set) var setConsistency: Double?
    @Published private(set) var setSpread: Double?
    @Published private(set) var setCoverageYaw: Double?
    @Published private(set) var setCoveragePitch: Double?

    /// Per-frame debug sub-signals, populated on the same throttle as `liveScore` from the current frame /
    /// detection. Shown ONLY behind the gated developer readout; they must never feed a capture decision.
    @Published private(set) var debugYaw: Double?
    @Published private(set) var debugPitch: Double?
    @Published private(set) var debugSharpness: Double?
    @Published private(set) var debugFacePx: Int?
    /// Composite breakdown for the readout: the pose and image factors whose product is the headline score,
    /// plus the old Apple `faceCaptureQuality` number (now a reference signal only). Updated on the throttle.
    @Published private(set) var debugPoseQuality: Double?
    @Published private(set) var debugImageQuality: Double?
    @Published private(set) var debugFaceQuality: Double?

    /// When recapturing an existing person, the id and name are fixed up front and the finished person
    /// reuses this id so the roster overwrites in place rather than creating a duplicate. nil for a
    /// brand-new enrolment.
    let existingID: UUID?
    var isRecapture: Bool { existingID != nil }

    let camera: CameraSession
    private let pipeline: RecognitionPipeline
    /// Image-derived capture-quality scorer (shared RecognitionKit type, so the app and the bench
    /// compute the identical number). Scores the full captured frame; recognition is unaffected.
    private let scorer = CaptureQualityScorer()
    private let haptic = UINotificationFeedbackGenerator()

    // Canonical state guarded by `lock` (touched from the camera background queue + UI).
    private let lock = NSLock()
    private var captures: [EnrolmentPose: QualityCapture] = [:]
    private var workingPose: EnrolmentPose = .straight
    /// The most recent live frame, kept so the manual shutter (`captureNow`) can run the capture pipeline
    /// on exactly what the operator is looking at. Guarded by `lock`; zeroed on reset/stop (ADR-0004).
    private var latestFrame: CGImage?
    /// The capture frozen for review, held until the operator taps Accept (commit) or Retake (discard).
    /// While non-nil the offer() pipeline skips instrumentation so the review gate stays stable.
    private var pendingCapture: (pose: EnrolmentPose, capture: QualityCapture)?
    /// Free-running frame counter so the extra Vision quality pass (faceCaptureQuality + sub-signals)
    /// runs on a subset of frames — every 6th — keeping the live preview smooth.
    private var frameTick = 0
    private let scoreThrottle = 6

    // Guidance thresholds (Refs #42). FIRST-GUESS starting values — calibrate on device against the gated
    // debug readout, which shows the raw sub-signals (sharp / facePx / live) these compare against. Tune,
    // don't trust blindly: the right numbers come from watching the readout during real enrolments.
    /// Below this `sharpness` (variance-of-Laplacian) the frame reads soft -> "Hold still".
    static let sharpnessHintBelow: Double = 80
    /// Face-box width below this fraction of the frame width reads as a small/distant face -> "Move closer".
    static let faceWidthFractionBelow: Double = 0.30
    /// Mean luminance (0..1) below this reads as a dim scene -> "Find more light".
    static let luminanceHintBelow: Double = 0.28

    /// - Parameters:
    ///   - existingID: pass an existing person's id to run enrolment in *recapture* mode — the finished
    ///     person keeps this id (and the supplied `name`) so the roster replaces their templates in place.
    ///   - name: a fixed starting name. nil mints a fresh "Member XXXX" default (new enrolment).
    init(pipeline: RecognitionPipeline, existingID: UUID? = nil, name: String? = nil) {
        self.pipeline = pipeline
        self.existingID = existingID
        self.camera = CameraSession(position: .front)   // selfie by default; flip for others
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
        captures.removeAll()
        workingPose = .straight
        pendingCapture = nil
        latestFrame = nil
        frameTick = 0
        lock.unlock()
        captured = []
        currentPose = .straight
        // Privacy invariant (ADR-0004): zero the in-memory review frame and all instrumentation. The
        // captured frame must not survive a reset / teardown.
        pendingSnapshot = nil
        pendingScore = nil
        liveScore = nil
        liveHint = nil
        setConsistency = nil; setSpread = nil; setCoverageYaw = nil; setCoveragePitch = nil
        debugYaw = nil; debugPitch = nil; debugSharpness = nil; debugFacePx = nil
        debugPoseQuality = nil; debugImageQuality = nil; debugFaceQuality = nil
        // Disarm: chaining into the next person returns to the pre-Start gate (camera choice + Start),
        // so beginning biometric capture for the new person is again a deliberate, consented action.
        // The camera keeps running for the live preview; the chosen camera is preserved.
        isCapturing = false
        if !isRecapture { name = Self.defaultName() }
    }

    static let allPoses = EnrolmentPose.allCases

    static func isComplete(capturedCount: Int) -> Bool { capturedCount >= allPoses.count }

    /// The target yaw/pitch for each pose, in the SAME transformed space `matches()` compares against
    /// (front-camera yaw negated, pitch negated — `let y = cameraIsFront ? yaw : -yaw; let p = -pitch`).
    /// These drive the headline composite's `poseQuality`, so the climbing score and the guidance hint
    /// agree. straight/smile centre at (0,0); left/right turn the yaw; up/down nod the pitch.
    static func target(for pose: EnrolmentPose) -> (y: Double, p: Double) {
        switch pose {
        case .straight: return (0, 0)
        case .smile:    return (0, 0)
        case .left:     return (-0.40, 0)
        case .right:    return (0.40, 0)
        case .up:       return (0, 0.30)
        case .down:     return (0, -0.30)
        }
    }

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
    func stop() {
        camera.stop()
        // Privacy invariant (ADR-0004): leaving the screen must not leave a captured frame in memory —
        // neither the frozen review snapshot nor the latest live frame the shutter would have used.
        lock.lock(); pendingCapture = nil; latestFrame = nil; lock.unlock()
        DispatchQueue.main.async {
            self.pendingSnapshot = nil
            self.pendingScore = nil
            self.liveHint = nil
        }
    }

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

    /// Re-capture a single pose: clear it and make it the current target. The re-armed pose flows back
    /// through the SAME Accept/Retake confirm when it is re-captured (capture-quality design §12). Any
    /// in-flight pending capture is dropped so the redo target is unambiguous.
    func redo(_ pose: EnrolmentPose) {
        lock.lock()
        captures[pose] = nil
        workingPose = pose
        pendingCapture = nil
        let capturedNow = Set(captures.keys)
        let committed = Array(captures.values)
        lock.unlock()
        captured = capturedNow
        currentPose = pose
        // Recompute the (debug-only) set summary off the now-smaller committed set, and zero any frozen
        // review frame the redo invalidated (ADR-0004).
        let cov = SetQuality.coverage(committed)
        setConsistency = SetQuality.consistency(committed)
        setSpread = SetQuality.spread(committed)
        setCoverageYaw = cov.yawRange
        setCoveragePitch = cov.pitchRange
        pendingSnapshot = nil
        pendingScore = nil
    }

    func finishedPerson() -> EnrolledPerson? {
        lock.lock(); let c = captures; lock.unlock()
        guard Self.isComplete(capturedCount: c.count), !name.isEmpty else { return nil }
        let ordered = Self.allPoses.compactMap { c[$0] }
        // Recapture keeps the existing id so the roster overwrites in place; a new enrolment mints one.
        if let id = existingID {
            return EnrolledPerson(id: id, name: name, captures: ordered)
        }
        return EnrolledPerson(name: name, captures: ordered)
    }

    /// Called per live frame on the camera background queue. INSTRUMENTS ONLY — it never captures. It keeps
    /// the preview live, stashes the latest frame for the manual shutter, and (throttled) publishes the live
    /// score + sub-signals + plain-English guidance. The actual capture happens in `captureNow()` when the
    /// operator taps the shutter (Refs #42 — auto-capture removed; capture is now an explicit manual action).
    private func offer(frame: CGImage, cameraIsFront: Bool) {
        // ALWAYS update the preview so the live viewport shows in both states (pre-Start and armed), keep the
        // latest frame for the shutter, and mark the camera running on the first frame so the view leaves the
        // "starting" placeholder.
        lock.lock(); latestFrame = frame; lock.unlock()
        DispatchQueue.main.async {
            self.previewImage = frame
            if self.cameraState != .running { self.cameraState = .running }
        }

        // Privacy invariant: NO Vision detection, pose check, alignment crop, or embedding until the
        // user has armed capture. Before Start, frames are display-only — nothing is detected or stored.
        guard isCapturing else { return }

        // A decision is pending: a captured snapshot is frozen on the review gate awaiting Accept/Retake.
        // Run NO instrumentation while it stands so the readout stays frozen on the reviewed shot (the
        // preview above keeps updating underneath). Instrumentation resumes after accept/retake clears it.
        lock.lock(); let awaiting = pendingCapture != nil; lock.unlock()
        guard !awaiting else { return }

        lock.lock(); let target = workingPose; let done = captures.count >= Self.allPoses.count
        frameTick &+= 1; let scoreThisFrame = frameTick % scoreThrottle == 0; lock.unlock()
        guard !done, scoreThisFrame else { return }

        // Throttled live instrumentation + guidance (NEVER a capture decision). sharpness, luminance and
        // faceCaptureQuality are extra Vision / image passes, so they run only every `scoreThrottle`
        // frames to keep the preview smooth. detectFaces here feeds the score + guidance only.
        let faceQuality = scorer.faceCaptureQuality(frame)   // Apple's number — debug reference only now
        let sharp = scorer.sharpness(frame)
        let lum = scorer.meanLuminance(frame)

        // Resolve a single clear face (exactly one, with a yaw/pitch). Used both for the sub-signals and to
        // drive the guidance rules. A nil here means rule 1 ("Center your face in the frame") fires.
        let detected = (try? pipeline.detectFaces(in: frame)) ?? []
        let face: FaceBox? = (detected.count == 1) ? detected[0] : nil
        let yaw = face?.yaw
        let pitch = face?.pitch
        let facePxWidth = face.map { Int($0.rect.width.rounded()) }
        // Face width as a fraction of frame width (drives the "Move closer" rule + the composite's framing term).
        let faceFraction: Double? = face.map { Double($0.rect.width) / Double(max(frame.width, 1)) }

        // The headline composite = poseQuality * imageQuality (both 0..1). poseQuality compares the live head
        // pose against this pose's target in the SAME transformed space matches() uses (front yaw negated,
        // pitch negated); imageQuality blends sharpness + luminance + face framing. nil (no signal) when there
        // is no single clear face, mirroring the "Center your face" guidance branch.
        var composite: Double? = nil
        var poseQ: Double? = nil
        var imageQ: Double? = nil
        if let yaw, let pitch, let faceFraction {
            let tY = cameraIsFront ? yaw : -yaw
            let tP = -pitch
            let goal = Self.target(for: target)
            let pq = scorer.poseQuality(yaw: tY, pitch: tP, targetYaw: goal.y, targetPitch: goal.p)
            let iq = scorer.imageQuality(sharpness: sharp, luminance: lum, faceFraction: faceFraction)
            poseQ = pq
            imageQ = iq
            composite = pq * iq
        }

        // Guidance: one hint at a time, first failing condition wins; settles to "Looks good - tap to
        // capture" when the frame is ready. Display-only — guidance never fires the shutter.
        let hint: String
        if let yaw, let pitch, let faceFraction {
            if !Self.matches(target, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront) {
                hint = target.instruction                                  // 2: head angle wrong for this pose
            } else if sharp < Self.sharpnessHintBelow {
                hint = "Hold still"                                        // 3: soft / motion-blurred
            } else if faceFraction < Self.faceWidthFractionBelow {
                hint = "Move closer"                                       // 4: face too small / distant
            } else if lum < Self.luminanceHintBelow {
                hint = "Find more light"                                   // 5: dim scene
            } else {
                hint = "Looks good - tap to capture"                      // 6: ready
            }
        } else {
            hint = "Center your face in the frame"                        // 1: no single clear face
        }

        DispatchQueue.main.async {
            self.liveScore = composite
            self.liveHint = hint
            self.debugYaw = yaw
            self.debugPitch = pitch
            self.debugSharpness = sharp
            self.debugFacePx = facePxWidth
            self.debugPoseQuality = poseQ
            self.debugImageQuality = imageQ
            self.debugFaceQuality = faceQuality
        }
    }

    /// The manual shutter action: capture a template from the most recent live frame. Runs the SAME pipeline
    /// the live preview never does (detect -> align -> embed -> score) and enters the existing Accept/Retake
    /// review gate. The only path that produces a capture (auto-capture was removed — Refs #42).
    func captureNow() {
        // Arm + single-decision guards: must be capturing, no review pending, and a frame in hand.
        guard isCapturing else { return }
        lock.lock()
        let awaiting = pendingCapture != nil
        let frame = latestFrame
        let target = workingPose
        lock.unlock()
        guard !awaiting, let frame else { return }

        // Require exactly one clear face with a pose. No clear face -> guide + a light failure cue, and do
        // NOT capture (fail loud, not a fabricated template).
        let detected = (try? pipeline.detectFaces(in: frame)) ?? []
        guard detected.count == 1, let yaw = detected[0].yaw, let pitch = detected[0].pitch else {
            DispatchQueue.main.async {
                self.liveHint = "No clear face - try again"
                self.haptic.notificationOccurred(.error)
            }
            return
        }

        // Enrol via the SAME standardise + landmark-align crop the recognition kernel uses (FaceAlignment),
        // so the stored template and the probe at capture time live in one canonical space (issue #44).
        guard let crop = FaceAlignment.alignedCrop(frame, detected[0]),
              let embedding = try? pipeline.embed(face: crop) else {
            DispatchQueue.main.async {
                self.liveHint = "No clear face - try again"
                self.haptic.notificationOccurred(.error)
            }
            return
        }

        // Score the FULL captured frame (not the 112x112 alignment crop) with the headline composite:
        // poseQuality (live head pose vs this pose's target, in the transformed space matches() uses) times
        // imageQuality (sharpness + luminance + face framing). Instrumentation only — recognition reads the
        // embedding, never the score. yaw/pitch are stored RAW (the values Vision reported), not transformed.
        let cameraIsFront = camera.position == .front
        let tY = cameraIsFront ? yaw : -yaw
        let tP = -pitch
        let goal = Self.target(for: target)
        let poseQ = scorer.poseQuality(yaw: tY, pitch: tP, targetYaw: goal.y, targetPitch: goal.p)
        let faceFraction = Double(detected[0].rect.width) / Double(max(frame.width, 1))
        let imageQ = scorer.imageQuality(sharpness: scorer.sharpness(frame),
                                         luminance: scorer.meanLuminance(frame),
                                         faceFraction: faceFraction)
        let score = poseQ * imageQ
        let capture = QualityCapture(pose: target.name, embedding: embedding,
                                     score: score, yaw: yaw, pitch: pitch)

        // Enter the Confirm state: hold the capture and the exact frame that earned the score IN MEMORY ONLY;
        // the operator now taps Accept (commit) or Retake (discard). Do NOT add to `captures`, do NOT advance
        // workingPose, do NOT fire the success haptic yet.
        lock.lock(); pendingCapture = (pose: target, capture: capture); lock.unlock()
        DispatchQueue.main.async {
            self.pendingSnapshot = frame
            self.pendingScore = score
            self.haptic.notificationOccurred(.warning)   // light "captured, review me" cue (not the keep buzz)
        }
    }

    /// Accept the frozen capture: commit it to the set, advance to the first unfilled pose, recompute the
    /// derived state + set summary, fire the keep haptic, and ZERO the in-memory snapshot (ADR-0004).
    func acceptPending() {
        lock.lock()
        guard let pending = pendingCapture else { lock.unlock(); return }
        captures[pending.pose] = pending.capture
        pendingCapture = nil
        workingPose = Self.allPoses.first { captures[$0] == nil } ?? pending.pose
        let capturedNow = Set(captures.keys)
        let nextPose = workingPose
        let committed = Array(captures.values)
        lock.unlock()

        let consistency = SetQuality.consistency(committed)
        let spread = SetQuality.spread(committed)
        let cov = SetQuality.coverage(committed)

        DispatchQueue.main.async {
            self.captured = capturedNow
            self.currentPose = nextPose
            self.setConsistency = consistency
            self.setSpread = spread
            self.setCoverageYaw = cov.yawRange
            self.setCoveragePitch = cov.pitchRange
            self.haptic.notificationOccurred(.success)   // buzz: this pose was kept
            // Privacy invariant (ADR-0004): the review frame is zeroed the instant the operator decides.
            self.pendingSnapshot = nil
            self.pendingScore = nil
        }
    }

    /// Discard the frozen capture: drop it, keep the SAME working pose (it re-arms for another shutter tap),
    /// and ZERO the in-memory snapshot (ADR-0004). Instrumentation + the shutter resume for the same pose.
    func retakePending() {
        lock.lock()
        pendingCapture = nil
        lock.unlock()
        DispatchQueue.main.async {
            // Privacy invariant (ADR-0004): the review frame is zeroed the instant the operator decides.
            self.pendingSnapshot = nil
            self.pendingScore = nil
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
