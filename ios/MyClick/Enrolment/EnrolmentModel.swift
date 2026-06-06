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

    /// The frozen frame awaiting an Accept/Retake decision. This is held in memory only, and it MUST be set
    /// to nil on accept, retake, reset, and any teardown — the frame is never written to disk or Photos
    /// (the load-bearing privacy invariant, ADR-0004). On accept the frame is MOVED (not discarded) into
    /// `capturedSnapshots[pose]` so the operator can review/redo a kept pose by its icon.
    @Published private(set) var pendingSnapshot: CGImage?
    /// The authoritative headline score of the frozen `pendingSnapshot`, shown next to it on the review gate.
    @Published private(set) var pendingScore: Double?

    /// Every ACCEPTED pose's snapshot, kept for the whole enrolment session so tapping a captured pose icon
    /// can show that exact frame again (review) with a Retake action. IN-MEMORY ONLY, never written to disk
    /// or Photos, and zeroed in full when the session ends — on save (explicit OR auto), on `reset()` (next
    /// person), on `stop()` (leaving), and per-pose on retake (ADR-0004, updated for the keep-snapshots flow).
    /// Mirrored to a @Published revision so SwiftUI re-renders when the dict changes (a plain dict mutation
    /// would not publish). The view reads frames via `snapshot(for:)`, never this dict directly.
    private var capturedSnapshots: [EnrolmentPose: CGImage] = [:]
    /// Bumped on every mutation of `capturedSnapshots` so views observing the model re-render. The dict itself
    /// stays private (CGImage is not Equatable-friendly to publish); this is the change signal.
    @Published private(set) var snapshotsRevision: Int = 0

    /// The pose the operator is currently REVIEWING (tapped its captured icon). Non-nil drives the per-pose
    /// review panel — the kept snapshot + its stored score + Retake/Done. nil when not reviewing.
    @Published private(set) var reviewingPose: EnrolmentPose?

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
    /// Raw smile metric (0..1) from the detected face's `outerLips`, on the same throttle. Gated debug only —
    /// folded into the SMILE pose's composite, never the matcher. nil when there is no single clear face or no
    /// mouth landmarks (Rev2 fallback).
    @Published private(set) var debugSmile: Double?

    /// DIAGNOSTIC (camera-flip/mirror, issue #4): the live camera-session readout — cached position /
    /// actual attached-device position / orientation enum being applied (e.g. `back/back right`).
    /// Refreshed on the same throttle as the other debug sub-signals. Gated developer readout only;
    /// observability only — never feeds a capture decision.
    @Published private(set) var debugCamera: String = ""

    /// When recapturing an existing person, the id and name are fixed up front and the finished person
    /// reuses this id so the roster overwrites in place rather than creating a duplicate. nil for a
    /// brand-new enrolment.
    let existingID: UUID?
    var isRecapture: Bool { existingID != nil }

    /// True once this session's captured person has been persisted (by the explicit "Save and add next" /
    /// "Save new photos" path, or by the auto-save-on-leave path). Guards against double-saving the same
    /// person when both the explicit save and the `.onDisappear` auto-save would fire (Item 4). Reset to
    /// false when a fresh person begins (`reset()`).
    private(set) var wasSaved = false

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
    /// Smile metric (0..1) below this, on the smile pose, reads as "not smiling enough" -> "Smile bigger".
    static let smileHintBelow: Double = 0.55
    /// Well below this, the nudge gets stronger -> "Give a big smile". Calibrate against the debug readout.
    static let smileHintBigger: Double = 0.30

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

    /// The kept in-memory snapshot for a pose, for the icon-tap review. nil for a pose not yet captured
    /// (the view then makes it the working pose instead of opening review). The frame is read-only — it is
    /// never copied to disk or Photos. Main-actor reads observe `snapshotsRevision` for re-render.
    func snapshot(for pose: EnrolmentPose) -> CGImage? { capturedSnapshots[pose] }

    /// The stored headline score (0..1) of a pose's committed capture, for the per-pose review readout.
    /// nil if the pose isn't captured. The view renders it as "N / 100".
    func captureScore(for pose: EnrolmentPose) -> Double? {
        lock.lock(); let s = captures[pose]?.score; lock.unlock()
        return s
    }

    /// Zero EVERY in-memory captured frame — the per-pose kept snapshots AND the transient review frame —
    /// and bump the revision so observers re-render. The single chokepoint the privacy invariant relies on:
    /// call it on save, reset, stop, and (per-pose variants aside) any teardown (ADR-0004). Touches
    /// @Published state, so callers invoke it on the main thread (as the rest of this model does for its
    /// derived state); `stop()` hops to main before calling it.
    private func zeroAllSnapshots() {
        capturedSnapshots.removeAll()
        pendingSnapshot = nil
        snapshotsRevision &+= 1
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
        // Privacy invariant (ADR-0004): zero the in-memory review frame, every kept per-pose snapshot, and
        // all instrumentation. No captured frame may survive into the next person.
        zeroAllSnapshots()
        reviewingPose = nil
        wasSaved = false
        pendingScore = nil
        liveScore = nil
        liveHint = nil
        setConsistency = nil; setSpread = nil; setCoverageYaw = nil; setCoveragePitch = nil
        debugYaw = nil; debugPitch = nil; debugSharpness = nil; debugFacePx = nil
        debugPoseQuality = nil; debugImageQuality = nil; debugFaceQuality = nil; debugSmile = nil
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
        // neither the frozen review snapshot, NOR any kept per-pose snapshot, nor the latest live frame
        // the shutter would have used.
        lock.lock(); pendingCapture = nil; latestFrame = nil; lock.unlock()
        DispatchQueue.main.async {
            self.zeroAllSnapshots()   // clears capturedSnapshots + pendingSnapshot
            self.reviewingPose = nil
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

    /// Open REVIEW of a captured pose by its icon: surface its kept snapshot + stored score with Retake/Done.
    /// For a pose NOT yet captured, there is nothing to review — make it the working pose to capture instead.
    /// Called from the icon tap on the main thread.
    func reviewOrSelect(_ pose: EnrolmentPose) {
        lock.lock(); let isCaptured = captures[pose] != nil; lock.unlock()
        if isCaptured {
            reviewingPose = pose            // drives the per-pose review panel (kept snapshot + score + Retake)
        } else {
            lock.lock(); workingPose = pose; lock.unlock()
            currentPose = pose              // just retarget the working pose; no review for an empty pose
        }
    }

    /// Dismiss the per-pose review without changing anything (the Done/back action). The kept snapshot stays.
    func endReview() { reviewingPose = nil }

    /// Re-capture a single pose: clear its committed capture, ZERO its kept snapshot, make it the current
    /// target, and resume live capture for it. The re-armed pose flows back through the SAME Accept/Retake
    /// confirm when it is re-captured (capture-quality design §12). Any in-flight pending capture is dropped
    /// so the redo target is unambiguous. Reached either from the per-pose review's Retake or (legacy) a
    /// direct icon tap.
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
        reviewingPose = nil
        // Privacy invariant (ADR-0004): zero THIS pose's kept snapshot — a redo invalidates the frame that
        // earned the old capture — and the transient review frame. Other poses' snapshots are untouched.
        capturedSnapshots[pose] = nil
        snapshotsRevision &+= 1
        // Recompute the (debug-only) set summary off the now-smaller committed set.
        let cov = SetQuality.coverage(committed)
        setConsistency = SetQuality.consistency(committed)
        setSpread = SetQuality.spread(committed)
        setCoverageYaw = cov.yawRange
        setCoveragePitch = cov.pitchRange
        pendingSnapshot = nil
        pendingScore = nil
    }

    /// The COMPLETE person (all six poses), for the explicit "Save and add next" / "Save new photos" button,
    /// which stays gated on completeness. nil until every pose is captured.
    func finishedPerson() -> EnrolledPerson? {
        lock.lock(); let c = captures; lock.unlock()
        guard Self.isComplete(capturedCount: c.count), !name.isEmpty else { return nil }
        return buildPerson(from: c)
    }

    /// A person from WHATEVER is captured so far (>= 1 accepted pose), for the auto-save-on-leave path
    /// (Item 4). Unlike `finishedPerson()` this does NOT require all six poses — a partial enrolment is
    /// better than losing the work. nil only when nothing was captured (or the name is blank).
    func partialPerson() -> EnrolledPerson? {
        lock.lock(); let c = captures; lock.unlock()
        guard c.count >= 1, !name.isEmpty else { return nil }
        return buildPerson(from: c)
    }

    /// Build the `EnrolledPerson` from a captured-pose map, in canonical pose order. Recapture keeps the
    /// existing id so the roster overwrites in place; a new enrolment mints one.
    private func buildPerson(from c: [EnrolmentPose: QualityCapture]) -> EnrolledPerson {
        let ordered = Self.allPoses.compactMap { c[$0] }
        if let id = existingID {
            return EnrolledPerson(id: id, name: name, captures: ordered)
        }
        return EnrolledPerson(name: name, captures: ordered)
    }

    /// Mark this session's person as persisted so the auto-save-on-leave path does not save them a second
    /// time. Called by the view's explicit-save action right after it hands the person to `onSave`.
    func markSaved() { wasSaved = true }

    /// True when there is at least one accepted pose to persist. Drives the view's auto-save-on-disappear
    /// guard (don't save an empty enrolment).
    var hasAnyCapture: Bool {
        lock.lock(); let n = captures.count; lock.unlock()
        return n >= 1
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
        // Raw smile metric for THIS frame (0..1; nil when no mouth landmarks). Display-only here; it is folded
        // into the composite below for the smile pose only, and surfaced in the gated debug readout.
        let smileMetric = face?.smile
        // Face width as a fraction of frame width (drives the "Move closer" rule + the composite's framing term).
        let faceFraction: Double? = face.map { Double($0.rect.width) / Double(max(frame.width, 1)) }

        // The headline composite = poseQuality * imageQuality (both 0..1). poseQuality compares the live head
        // pose against this pose's target in the SAME transformed space matches() uses (front yaw negated,
        // pitch negated); imageQuality blends sharpness + luminance + face framing. nil (no signal) when there
        // is no single clear face, mirroring the "Center your face" guidance branch.
        var composite: Double? = nil
        var poseQ: Double? = nil
        var imageQ: Double? = nil
        // The transformed live pose (tY, tP) and the pose's target (goal), in the space matches() compares in.
        // Held outside the if so the directional guidance below reuses the exact same numbers as the score.
        var tY: Double? = nil
        var tP: Double? = nil
        let goal = Self.target(for: target)
        if let yaw, let pitch, let faceFraction {
            let transformedY = cameraIsFront ? yaw : -yaw
            let transformedP = -pitch
            tY = transformedY
            tP = transformedP
            let pq = scorer.poseQuality(yaw: transformedY, pitch: transformedP, targetYaw: goal.y, targetPitch: goal.p)
            let iq = scorer.imageQuality(sharpness: sharp, luminance: lum, faceFraction: faceFraction)
            poseQ = pq
            imageQ = iq
            // The SMILE pose folds in the smile metric so a centred-but-neutral face does NOT score high; every
            // other pose uses 1.0 (unchanged). A missing smile metric (no mouth landmarks) counts as 0 for the
            // smile pose so it can't pass on a blank signal.
            let smileFactor = (target == .smile) ? (smileMetric ?? 0) : 1.0
            composite = pq * iq * smileFactor
        }

        // Directional, corrective guidance (Item 2): one hint at a time, first failing condition wins.
        // Distance to target picks the dominant axis and tells the user which way to MOVE to reduce it,
        // rather than just naming the pose. Settles to a "hold it" confirmation when at target + image ok.
        // Display-only — guidance never fires the shutter.
        // SIGN NOTE: the pitch transform is `p = -pitch` and front-camera yaw is mirrored, so the up/down and
        // left/right wording below is a FIRST GUESS confirmable only on device. Each comparison is kept
        // separate and individually flippable — flip the one comparison if a nudge points the wrong way.
        let hint: String
        if let tY, let tP, let faceFraction {
            let dY = tY - goal.y        // yaw delta to target (transformed space)
            let dP = tP - goal.p        // pitch delta to target (transformed space)
            let holdTolerance = 0.12    // tunable: within this distance the pose is "at target"
            let distance = (dY * dY + dP * dP).squareRoot()
            if distance > holdTolerance {
                // Not at target yet — nudge the axis with the larger absolute delta toward the target.
                if abs(dP) >= abs(dY) {
                    // PITCH axis. tP > target means looking too HIGH (head tipped up past the goal) -> lower;
                    // tP < target means looking too LOW -> lift. Flip this if it nudges the wrong way on device.
                    hint = dP > 0 ? "Lower your head a little" : "Lift your chin a little"
                } else {
                    // YAW axis. tY > target means turned too far one way; nudge back toward target.
                    // Flip this if "left"/"right" point the wrong way on device (front camera is mirrored).
                    hint = dY > 0 ? "Turn your head left a touch" : "Turn your head right a touch"
                }
            } else if sharp < Self.sharpnessHintBelow {
                hint = "Hold still"                                        // soft / motion-blurred
            } else if faceFraction < Self.faceWidthFractionBelow {
                hint = "Move closer"                                       // face too small / distant
            } else if lum < Self.luminanceHintBelow {
                hint = "Find more light"                                   // dim scene
            } else if target == .smile && (smileMetric ?? 0) < Self.smileHintBelow {
                // Centred + clean but not smiling enough: ask for a smile (the smile pose only). Two tiers so a
                // near-neutral face gets a stronger nudge than a faint smile.
                hint = (smileMetric ?? 0) < Self.smileHintBigger ? "Give a big smile" : "Smile bigger"
            } else {
                // At target + image ok. The straight/smile poses get a "looking straight" confirmation; the
                // turned/nodded poses confirm the held pose.
                hint = (target == .straight || target == .smile)
                    ? "Hold it - looking straight"
                    : "Hold it - \(target.name) pose"
            }
        } else {
            hint = "Center your face in the frame"                        // no single clear face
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
            self.debugSmile = smileMetric
            // DIAGNOSTIC (camera-flip/mirror): surface the live camera state for the developer readout.
            self.debugCamera = self.camera.debugCameraState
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
        // Smile pose only: fold in the smile metric so a kept smile shot reflects an actual smile. Mirrors the
        // live composite in offer(); every other pose uses 1.0. Missing metric (no mouth landmarks) -> 0.
        let smileFactor = (target == .smile) ? (detected[0].smile ?? 0) : 1.0
        let score = poseQ * imageQ * smileFactor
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
    /// derived state + set summary, fire the keep haptic, and — instead of discarding the reviewed frame —
    /// MOVE it into `capturedSnapshots[pose]` so the operator can review/redo this pose by its icon. The
    /// transient `pendingSnapshot` is cleared; the kept frame still lives ONLY in memory (ADR-0004).
    func acceptPending() {
        lock.lock()
        guard let pending = pendingCapture else { lock.unlock(); return }
        captures[pending.pose] = pending.capture
        pendingCapture = nil
        workingPose = Self.allPoses.first { captures[$0] == nil } ?? pending.pose
        let capturedNow = Set(captures.keys)
        let nextPose = workingPose
        let acceptedPose = pending.pose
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
            // Keep-snapshots flow (ADR-0004 updated): MOVE the reviewed frame into the kept-snapshots dict
            // (still in-memory only, never disk/Photos) rather than zeroing it, then clear only the transient
            // review frame. The kept frame is zeroed later by save/reset/stop/retake.
            if let frame = self.pendingSnapshot {
                self.capturedSnapshots[acceptedPose] = frame
                self.snapshotsRevision &+= 1
            }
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
