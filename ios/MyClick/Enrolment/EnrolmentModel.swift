import SwiftUI
import AVFoundation
import CoreGraphics
import UIKit
import RecognitionKit

/// The six enrolment looks, in canonical slot order. The harvester fills these as the subject moves
/// naturally; it does NOT march through them one at a time.
enum EnrolmentPose: Int, CaseIterable, Identifiable {
    case straight, left, right, up, down, smile
    var id: Int { rawValue }

    /// The pose label stored on a `QualityCapture` (e.g. "straight", "left"). Derived from the case
    /// name so it stays in lockstep with the enum.
    var name: String { String(describing: self) }

    /// Short label shown inside a slot / on a review thumbnail (what look that slot is waiting for).
    var label: String {
        switch self {
        case .straight: return "Front"
        case .left:     return "Left"
        case .right:    return "Right"
        case .up:       return "Up"
        case .down:     return "Down"
        case .smile:    return "Smile"
        }
    }

    /// A single, calm directional nudge used when the harvester wants this look and is not getting it.
    var nudge: String {
        switch self {
        case .straight: return "Look straight at me"
        case .left:     return "Turn your head left"
        case .right:    return "Turn your head right"
        case .up:       return "Tip your head up"
        case .down:     return "Tip your head down"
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

/// Where the enrolment flow is right now. Capture (harvest or single-slot recapture) vs review.
enum EnrolmentPhase: Equatable {
    /// Filling whichever of the six slots are still empty, in any order, as the subject moves.
    case harvesting
    /// Hunting for exactly one look (a redo): every other angle is ignored until this slot fills.
    case recapturing(EnrolmentPose)
    /// All six slots filled (or returned from a recapture); the user names + confirms here.
    case review
}

/// A wider, in-memory-only review snapshot for one filled slot: the captured frame cropped to a
/// GENEROUS context box around the face (so Carl can actually judge the shot), plus the rectangle —
/// in this snapshot's own pixel space — where the matcher crop sits. The view overlays that rect as a
/// dashed marker. Carries the stored capture score so the review badge reuses the exact value computed
/// at capture. No frame ever leaves memory or hits disk (ADR-0004 / protocol Flow A).
struct SlotReview {
    /// The wider context crop (face box expanded ~0.9 on each side, clamped to frame). In-memory only.
    let image: CGImage
    /// The matcher-crop extent, in `image`'s pixel coordinates (top-left origin). A faithful
    /// approximation of the aligned-crop region: the square-margin box `FaceAlignment` uses as its
    /// fallback (`rect` expanded by `FaceAlignment.marginFraction`, squared, clamped). Landmark
    /// alignment may rotate/scale the actual crop slightly, so this is an approximation, not exact.
    let matcherRect: CGRect
    /// The headline composite score (0...1) stored on the slot's `QualityCapture`. Display-only.
    let score: Double
}

/// Continuous-harvest enrolment.
///
/// The camera runs the whole time. Every live frame is checked (on the camera queue) for a single
/// face; the composite capture-quality score (RecognitionKit's `CaptureQualityScorer`:
/// `poseQuality * imageQuality * smileFactor`) is computed against the candidate slot's target angles.
/// When a still-empty slot's pose is satisfied AND the score clears the capture threshold (with a light
/// stability streak so one fluke frame can't fill a slot), that slot is captured: a `QualityCapture` is
/// built (embedding via `FaceAlignment.alignedCrop` — THE matcher crop, unchanged — plus the computed
/// score and raw yaw/pitch), a wider in-memory review snapshot is kept, the slot thumbnail animates in,
/// and a light haptic fires. The user is never asked to hold a pose. When all six slots are filled we go
/// to review. From review the user can redo any one slot (targeted recapture) or confirm.
///
/// In-memory only: every frame, crop, and snapshot lives only in this object's lock-guarded state and is
/// zeroed on confirm, reset, stop (leave), recapture (per slot), and via `zeroAllSnapshots()` on teardown.
/// No frame/crop/snapshot is ever written to disk (the load-bearing privacy invariant; enrolment is
/// protocol Flow A — memory-only).
///
/// Not @MainActor; @Published mutations are dispatched to main. Canonical capture state is guarded by
/// `lock` because it is touched from both the camera background queue and the UI.
final class EnrolmentModel: NSObject, ObservableObject {
    @Published var name: String = ""
    @Published var previewImage: CGImage?
    @Published private(set) var phase: EnrolmentPhase = .harvesting
    @Published private(set) var cameraIsFront: Bool = true
    /// Has the user armed capture? Until this flips true via `start()`, the camera runs and feeds the
    /// live preview but NO biometric processing happens — frames are display-only. Arming is the
    /// deliberate, consented step that begins face detection / cropping / embedding.
    @Published private(set) var isCapturing: Bool = false
    /// Backwards-compatible alias the view (and tests) switch on for the armed UI. Mirrors `isCapturing`.
    var hasStarted: Bool { isCapturing }
    /// The camera the user picked. nil until they choose, which keeps Start disabled. The live preview
    /// defaults to the front camera regardless, so the backdrop is live before a choice is made.
    @Published private(set) var selectedCamera: Facing?
    /// Camera lifecycle for the viewport (preview / starting / denied / no-input). Drives a loud error
    /// state instead of a forever-spinner when access is denied or no input attaches.
    @Published private(set) var cameraState: CameraAccessState = .starting

    /// The captured face thumbnails, by slot. Presence drives the filled/empty slot UI (no colour);
    /// these are the WIDER context crops (the review snapshots), shown both on the capture strip and the
    /// review grid. IN-MEMORY ONLY, zeroed on confirm/reset/stop/recapture. The view reads via this dict
    /// (mirrored to a revision counter for SwiftUI re-render).
    @Published private(set) var thumbnails: [EnrolmentPose: CGImage] = [:]
    /// A single, calm hint ("Turn your head left"), or nil for a quiet screen. One at a time. Surfaced
    /// only when a real face is present but matches no still-needed slot — never into an empty room.
    @Published private(set) var nudge: String?

    /// Developer-only live readout: the composite capture score (0...1) the harvest loop just computed for
    /// the still-needed slot the current head pose matches. nil when no face is present, or the face matches
    /// no still-needed slot (review, or pointed at an already-filled angle). Set on the camera queue in
    /// `offer(...)` and mirrored to main here. Display-only — it never feeds the capture decision, and the
    /// UI that reads it is gated behind the existing "Capture quality readout" toggle.
    @Published private(set) var liveScore: Double?

    /// When recapturing an existing person, the id and name are fixed up front and the finished person
    /// reuses this id so the roster overwrites in place rather than creating a duplicate. nil for a
    /// brand-new enrolment.
    let existingID: UUID?
    var isRecapture: Bool { existingID != nil }

    /// The stable id used when persisting a NEW enrolment. Minted once per fresh person and reused by every
    /// auto-save (leave / completion / Next) so repeated upserts update ONE roster record instead of
    /// creating duplicates. Regenerated only when `beginNextPerson()` starts a fresh person. Recapture
    /// ignores this and uses `existingID` instead.
    private var newPersonID = UUID()

    /// The id the persisted person must carry: the existing person's id in recapture mode, otherwise this
    /// session's stable new-person id. Both the completion path and the leave path read this, so a person
    /// committed three times lands as a single record.
    var personID: UUID { existingID ?? newPersonID }

    /// True once this session's person has been persisted (Confirm / Confirm & Next). Guards a second
    /// save and is reset when a fresh person begins.
    private(set) var wasSaved = false

    let camera: CameraSession
    private let pipeline: RecognitionPipeline
    /// Image-derived capture-quality scorer (shared RecognitionKit type, so the app and the bench compute
    /// the identical number). Scores the full captured frame; recognition is unaffected.
    private let scorer = CaptureQualityScorer()
    private let haptic = UINotificationFeedbackGenerator()

    // MARK: - Tunables (calibrate on device against the dev score readout)

    /// The DEFAULT composite capture threshold on the 0...1 `poseQuality * imageQuality * smileFactor`
    /// score. A frame whose composite clears the live threshold (with its pose satisfied) is eligible to
    /// fill a slot. 0.5 is the working starting point — too high never captures off-axis looks, too low
    /// captures soft frames. The LIVE value (see `captureThreshold` below) is what the loop actually reads
    /// each frame; this constant only seeds it and is the fallback when no settings value is supplied.
    static let defaultCaptureThreshold: Double = 0.5

    /// Three-quarter turn threshold for the left/right slots. The harvest wants a clearly off-axis view
    /// so left/right templates are genuinely turned. Start at 0.32 and tune on device.
    // TODO(tune-on-device): three-quarter turn threshold; tuned with Carl on a real device.
    static let turnThreshold: Double = 0.32

    /// How far (each side) the face box is expanded to make the WIDER review snapshot, as a fraction of
    /// the box size, before clamping to the frame. ~0.9 gives real context around the face so the shot is
    /// judgeable. Does NOT affect the embedding (that is the unchanged `FaceAlignment.alignedCrop`).
    // TODO(tune-on-device): review-context margin; purely a review-readability knob.
    static let reviewContextMargin: CGFloat = 0.9

    /// A frame must clear the pose + score gate this many times in a row before it is harvested. A light
    /// stability check so a single fluke qualifying frame mid-motion does not fill a slot.
    private let qualityStreakRequired = 2

    /// After this many consecutive frames with a usable face that matches NO still-needed slot, surface a
    /// single calm nudge toward the next empty slot. Keeps the live screen quiet most of the time.
    private let nudgeAfterFrames = 12

    // MARK: - Canonical state (guarded by `lock`)

    private let lock = NSLock()
    /// The committed captures, one per filled slot (pose, embedding, score, raw yaw, raw pitch). The
    /// embedding is already extracted at capture time via the matcher crop, so confirm needs no camera.
    private var captures: [EnrolmentPose: QualityCapture] = [:]
    /// The wider in-memory review snapshots, one per filled slot (context crop + matcher-rect + score).
    /// Held ONLY here until confirm/cancel/dismiss/recapture, then zeroed. NEVER written to disk.
    private var reviews: [EnrolmentPose: SlotReview] = [:]
    /// Canonical phase read by the camera background queue (the @Published `phase` mirrors it for the UI).
    private var workingPhase: EnrolmentPhase = .harvesting
    private var qualityStreak = 0
    private var framesSinceProgress = 0
    /// The live composite capture threshold the harvest loop reads each frame. Lock-guarded because it is
    /// written from the UI (the Settings slider, mirrored via `setCaptureThreshold`) and read on the camera
    /// background queue. Seeds to the 0.5 default; the enrolment view pushes the persisted AppSettings value
    /// on appear and on every live drag, so dragging the slider takes effect immediately without re-arming.
    private var liveCaptureThreshold: Double = EnrolmentModel.defaultCaptureThreshold

    /// - Parameters:
    ///   - existingID: pass an existing person's id to run enrolment in *recapture* mode — the finished
    ///     person keeps this id (and the supplied `name`) so the roster replaces their captures in place.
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

    static let allPoses = EnrolmentPose.allCases

    static func isComplete(filledCount: Int) -> Bool { filledCount >= allPoses.count }

    /// The target yaw/pitch for each pose, in the SAME transformed space `matches()` compares against
    /// (front-camera yaw negated, pitch negated). These drive `poseQuality`. straight/smile centre at
    /// (0,0); left/right turn the yaw; up/down nod the pitch.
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

    /// Whether the live head pose satisfies a target pose. The front camera is mirrored, which flips
    /// apparent left/right, so we negate yaw for the front camera. Signs/thresholds are tuned on device.
    static func matches(_ pose: EnrolmentPose, yaw: Double, pitch: Double, cameraIsFront: Bool,
                        center: Double = 0.12, turn: Double = turnThreshold, nod: Double = 0.16,
                        smileCenter: Double = 0.30) -> Bool {
        // Tuned on device: front (mirrored) and rear cameras are mirror-opposite in yaw, and the
        // reported pitch reads inverted, so negate it for both.
        let y = cameraIsFront ? yaw : -yaw
        let p = -pitch
        switch pose {
        case .straight: return abs(y) < center && abs(p) < center
        case .smile:    return abs(y) < smileCenter && abs(p) < smileCenter   // lenient: smile shifts pose
        case .left:  return y < -turn
        case .right: return y >  turn
        case .up:    return p >  nod
        case .down:  return p < -nod
        }
    }

    // MARK: - Snapshot accessors + zeroing

    /// The wider review snapshot for a slot (context image + matcher-rect + score) for the dashed-crop
    /// review overlay. nil for an unfilled slot. The image is read-only and never copied to disk.
    func review(for pose: EnrolmentPose) -> SlotReview? {
        lock.lock(); let r = reviews[pose]; lock.unlock()
        return r
    }

    /// The stored headline score (0...1) of a slot's committed capture, for the review badge. nil if the
    /// slot isn't filled.
    func captureScore(for pose: EnrolmentPose) -> Double? {
        lock.lock(); let s = captures[pose]?.score; lock.unlock()
        return s
    }

    /// Push the live capture threshold the harvest loop should use from now on. Called from the enrolment
    /// view on appear and on every change of the Settings > Developer slider, so the camera-queue loop —
    /// which reads `liveCaptureThreshold` under the lock each frame — picks up a drag immediately, with no
    /// re-arm. Lock-guarded to cross the UI -> camera-queue boundary safely.
    func setCaptureThreshold(_ value: Double) {
        lock.lock(); liveCaptureThreshold = value; lock.unlock()
    }

    /// Zero EVERY in-memory captured frame, crop, and snapshot. The single chokepoint the privacy
    /// invariant relies on: call it on confirm, reset, stop, and any teardown (ADR-0004 / Flow A). The
    /// only references to the CoreGraphics backing buffers are here, so clearing releases them.
    func zeroAllSnapshots() {
        lock.lock()
        reviews.removeAll()
        lock.unlock()
        DispatchQueue.main.async { self.thumbnails = [:] }
    }

    // MARK: - Lifecycle

    /// Power the camera on for PREVIEW ONLY, with an explicit permission check. Call this from the
    /// enrolment screen's `.task`. The session runs and feeds `previewImage`, but no biometric processing
    /// happens until `start()` arms it. Fails loud on denial (no silent spinner).
    @MainActor
    func powerOnCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            beginPreview()
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            if granted { beginPreview() } else { cameraState = .denied }
        case .denied, .restricted:
            cameraState = .denied
        @unknown default:
            cameraState = .denied
        }
    }

    /// Configure + start the session for live preview. Assumes permission is granted. Idempotent at the
    /// CameraSession layer; the configure call seeds orientation + inputs.
    @MainActor
    private func beginPreview() {
        cameraState = .starting
        haptic.prepare()
        camera.configure()
        camera.start()
        if !camera.hasInput { cameraState = .noInput }
    }

    /// Arm capture: the Start button action. The camera is ALREADY running (from powerOnCamera); this
    /// only flips on biometric processing in the harvest loop. Idempotent and gated on a camera choice.
    func start() {
        guard !isCapturing, selectedCamera != nil else { return }
        isCapturing = true
    }

    func stop() {
        camera.stop()
        // Privacy invariant (ADR-0004 / Flow A): leaving the screen must not leave any captured crop or
        // snapshot in memory. Confirmation is an explicit action on the review screen; an un-confirmed
        // session is dropped here.
        zeroAllSnapshots()
        DispatchQueue.main.async {
            self.nudge = nil
            self.liveScore = nil
        }
    }

    /// Point the live preview at a specific camera (the selector taps), and record the choice so Start
    /// can enable. Switches only if the requested side differs from the current one.
    func selectCamera(_ facing: Facing) {
        selectedCamera = facing
        camera.select(position: facing.position)
        DispatchQueue.main.async { self.cameraIsFront = (facing.position == .front) }
    }

    func flipCamera() {
        camera.switchCamera()
        DispatchQueue.main.async {
            self.cameraIsFront = (self.camera.position == .front)
            self.selectedCamera = self.cameraIsFront ? .myself : .inFront
        }
    }

    /// Clear all slots and start a fresh person with a new default name. Camera keeps running, but capture
    /// is disarmed so beginning biometric capture for the new person is again a deliberate, consented act.
    /// In recapture mode the name is fixed, so it is preserved, not regenerated. Zeroes all snapshots.
    func reset() {
        lock.lock()
        captures.removeAll()
        reviews.removeAll()
        workingPhase = .harvesting
        qualityStreak = 0
        framesSinceProgress = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails = [:]
            self.nudge = nil
            self.liveScore = nil
            self.phase = .harvesting
            self.wasSaved = false
            self.isCapturing = false
            if !self.isRecapture { self.name = Self.defaultName() }
        }
    }

    /// Begin a FRESH person while KEEPING capture armed and the camera running. The "Next" action: the
    /// current person has already been committed (auto-saved), so this only clears the slots + snapshots,
    /// mints a NEW stable id (so the next person upserts to its own record, not the previous one), resets a
    /// fresh "Member XXXX" default name, and returns to harvesting — WITHOUT disarming. `isCapturing` stays
    /// true, so the harvest loop keeps running with no re-Start and no camera re-pick. Distinct from
    /// `reset()`, which disarms (a fresh person there must re-arm via Start). Zeroes all snapshots first
    /// (ADR-0004 / Flow A: no captured crop or snapshot may survive into the next person).
    func beginNextPerson() {
        lock.lock()
        captures.removeAll()
        reviews.removeAll()
        workingPhase = .harvesting
        qualityStreak = 0
        framesSinceProgress = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails = [:]
            self.nudge = nil
            self.liveScore = nil
            self.phase = .harvesting
            self.wasSaved = false
            self.newPersonID = UUID()          // a fresh record for the next person
            self.name = Self.defaultName()
            // isCapturing deliberately stays true: capture remains armed for the next person.
        }
    }

    /// Mark this session's person as persisted (Confirm / Confirm & Next), so a stray teardown does not
    /// re-handle the same person.
    func markSaved() { wasSaved = true }

    // MARK: - Review / recapture / confirm

    /// Move to review (all six are filled). Called from the harvest loop.
    private func enterReview() {
        lock.lock(); workingPhase = .review; lock.unlock()
        DispatchQueue.main.async {
            self.nudge = nil
            self.phase = .review
        }
    }

    /// Redo exactly one slot: drop its capture + snapshot and hunt for ONLY that look, ignoring all other
    /// angles, then return to review when it refills. Privacy invariant: the redone slot's crop/snapshot
    /// is zeroed immediately (its old frame is invalidated); the other five are untouched.
    func recapture(_ pose: EnrolmentPose) {
        lock.lock()
        captures[pose] = nil
        reviews[pose] = nil
        workingPhase = .recapturing(pose)
        qualityStreak = 0
        framesSinceProgress = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails[pose] = nil
            self.nudge = pose.nudge
            self.phase = .recapturing(pose)
        }
    }

    /// The person to persist from WHATEVER is currently captured, for the auto-save commit path (leave,
    /// completion, Next). Built from the already-committed captures (embeddings extracted at capture time),
    /// in canonical pose order, carrying the stable `personID` and the current trimmed name. PARTIALS are
    /// allowed — one or more captures is enough (Carl confirmed). Returns nil only when there is nothing to
    /// save: zero captures, or a blank name. Because it always uses `personID`, committing the same session
    /// repeatedly upserts a single roster record (no duplicates).
    func currentPerson() -> EnrolledPerson? {
        lock.lock(); let c = captures; lock.unlock()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, !trimmed.isEmpty else { return nil }
        let ordered = Self.allPoses.compactMap { c[$0] }
        return EnrolledPerson(id: personID, name: trimmed, captures: ordered)
    }

    /// The COMPLETE person (all six slots). Built from the already-committed captures (embeddings extracted
    /// at capture time), in canonical pose order, carrying the stable `personID`. nil until every slot is
    /// filled or the name is blank — the stricter completeness gate over `currentPerson()`, used by tests
    /// that assert on a fully-filled set.
    func finishedPerson() -> EnrolledPerson? {
        lock.lock(); let c = captures; lock.unlock()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isComplete(filledCount: c.count), !trimmed.isEmpty else { return nil }
        let ordered = Self.allPoses.compactMap { c[$0] }
        return EnrolledPerson(id: personID, name: trimmed, captures: ordered)
    }

    // MARK: - Harvest loop

    /// Called per live frame on the camera background queue. Keeps the preview live and (once armed)
    /// hunts for qualifying frames to fill still-needed slots. Pure instrumentation otherwise — it never
    /// captures garbage to "make progress".
    private func offer(frame: CGImage, cameraIsFront: Bool) {
        // ALWAYS update the preview (both pre-arm and armed) and mark the camera running on the first frame.
        DispatchQueue.main.async {
            self.previewImage = frame
            if self.cameraState != .running { self.cameraState = .running }
        }

        // Privacy invariant: NO detection / crop / embed until the user has armed capture.
        guard isCapturing else { return }

        // Read phase + still-needed slots + the live capture threshold under the lock (no hop to main).
        lock.lock()
        let phaseNow = workingPhase
        let filled = Set(captures.keys)
        let threshold = liveCaptureThreshold
        lock.unlock()
        guard let targets = neededTargets(for: phaseNow, filled: filled), !targets.isEmpty else {
            publishLiveScore(nil)   // review (or nothing needed): the loop does no capturing
            return
        }

        // Require exactly one clear face with a pose. No face / multiple / no pose -> skip silently and
        // reset the streak (fail loud, never fabricate a template).
        guard let faces = try? pipeline.detectFaces(in: frame),
              faces.count == 1,
              let yaw = faces[0].yaw, let pitch = faces[0].pitch else {
            publishLiveScore(nil)
            resetStreak()
            return
        }
        let face = faces[0]

        // Which needed slot does this pose fall into? In harvest, the first matching slot in canonical
        // order wins (a frontal face fills `.straight` before `.smile`). In recapture, `targets` is the
        // single slot, so only that look matches.
        guard let slot = targets.first(where: {
            Self.matches($0, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront)
        }) else {
            // A usable face, but not in any needed bucket. After a while, nudge toward a slot.
            publishLiveScore(nil)
            advanceNoMatchAndMaybeNudge(targets: targets)
            resetStreakKeepingNudgeCounter()
            return
        }

        // Composite capture-quality score (RecognitionKit's CaptureQualityScorer), computed against THIS
        // slot's target angles in the transformed space matches() uses. poseQuality * imageQuality, with
        // the smile factor folded in for the smile slot only (mirrors the recognition-side capture path).
        let goal = Self.target(for: slot)
        let transformedY = cameraIsFront ? yaw : -yaw
        let transformedP = -pitch
        let poseQ = scorer.poseQuality(yaw: transformedY, pitch: transformedP,
                                       targetYaw: goal.y, targetPitch: goal.p)
        let faceFraction = Double(face.rect.width) / Double(max(frame.width, 1))
        let imageQ = scorer.imageQuality(sharpness: scorer.sharpness(frame),
                                         luminance: scorer.meanLuminance(frame),
                                         faceFraction: faceFraction)
        let smileFactor = (slot == .smile) ? (face.smile ?? 0) : 1.0
        let score = poseQ * imageQ * smileFactor

        // Developer readout: surface the score for the slot the current pose matches (display-only; the
        // capture decision below is unchanged). Mirrored to main; gated in the UI by the readout toggle.
        publishLiveScore(score)

        guard score >= threshold else {
            // Pose matched but the shot isn't good enough yet. Don't capture a soft frame; reset the
            // streak so quality has to be sustained, and keep the screen quiet (pose is on-target).
            resetStreak()
            return
        }

        // Light stability: require a short qualifying streak so one fluke frame doesn't fill a slot.
        lock.lock()
        qualityStreak += 1
        let ready = qualityStreak >= qualityStreakRequired
        lock.unlock()
        guard ready else { return }

        // THE matcher crop (eye-aligned 112x112, or square-margin fallback) — unchanged, so enrolment and
        // recognition share one embedding space. Fail loud if it can't be produced (skip, don't fabricate).
        guard let crop = FaceAlignment.alignedCrop(frame, face),
              let embedding = try? pipeline.embed(face: crop) else {
            resetStreak()
            return
        }

        let capture = QualityCapture(pose: slot.name, embedding: embedding,
                                     score: score, yaw: yaw, pitch: pitch)
        // The WIDER review snapshot: context crop + matcher-rect (for the dashed marker) + score. Memory only.
        let snapshot = makeReviewSnapshot(frame: frame, face: face, score: score)
        captureSlot(capture: capture, snapshot: snapshot, into: slot)
    }

    /// Commit a capture + its review snapshot into a slot, surface its thumbnail with a haptic, and
    /// advance the phase if the set is now complete or the single recapture is done.
    private func captureSlot(capture: QualityCapture, snapshot: SlotReview?, into slot: EnrolmentPose) {
        lock.lock()
        captures[slot] = capture
        if let snapshot { reviews[slot] = snapshot }
        qualityStreak = 0
        framesSinceProgress = 0
        let filledNow = Set(captures.keys)
        let wasRecapturing: Bool = { if case .recapturing = workingPhase { return true } else { return false } }()
        lock.unlock()

        DispatchQueue.main.async {
            self.thumbnails[slot] = snapshot?.image
            self.nudge = nil
            self.haptic.notificationOccurred(.success)   // light buzz: this slot was captured
        }
        // All six filled -> review. A single-slot redo grabbed its one frame -> back to review.
        if Self.isComplete(filledCount: filledNow.count) || wasRecapturing {
            enterReview()
        }
    }

    /// Build the wider in-memory review snapshot for a slot: crop the captured frame to a generous context
    /// box around the face (clamped to the frame) so there is real context around the face, and compute
    /// where the matcher crop sits within that snapshot for the dashed overlay. Returns nil only if the
    /// context crop can't be rendered (the slot is then captured without a review image — still scored).
    private func makeReviewSnapshot(frame: CGImage, face: FaceBox, score: Double) -> SlotReview? {
        let frameBounds = CGRect(x: 0, y: 0, width: CGFloat(frame.width), height: CGFloat(frame.height))
        let rect = face.rect

        // Wider context box: expand the face box by reviewContextMargin on each side, clamp to the frame.
        let mx = rect.width * Self.reviewContextMargin
        let my = rect.height * Self.reviewContextMargin
        let context = rect.insetBy(dx: -mx, dy: -my).intersection(frameBounds).integral
        guard !context.isEmpty, let image = frame.cropping(to: context) else { return nil }

        // The matcher-crop extent, expressed in the CONTEXT snapshot's own pixel space. This mirrors
        // FaceAlignment's square-margin fallback region (rect expanded by FaceAlignment.marginFraction,
        // squared about the face centre, clamped to the frame) translated into snapshot coordinates. It is
        // a faithful APPROXIMATION of the aligned-crop extent — eye-alignment may rotate/scale slightly.
        let fmx = rect.width * FaceAlignment.marginFraction
        let fmy = rect.height * FaceAlignment.marginFraction
        let expanded = rect.insetBy(dx: -fmx, dy: -fmy)
        let side = max(expanded.width, expanded.height)
        let square = CGRect(x: expanded.midX - side / 2, y: expanded.midY - side / 2,
                            width: side, height: side).intersection(frameBounds)
        // Translate from frame coords into the context snapshot's coords (origin at context.origin).
        let matcherRect = square.offsetBy(dx: -context.minX, dy: -context.minY)

        return SlotReview(image: image, matcherRect: matcherRect, score: score)
    }

    // MARK: - Targets + nudges

    /// The slots the harvester should currently try to fill, or nil when nothing is being harvested
    /// (review). Harvest -> all empties in canonical order; recapture -> just that one look.
    private func neededTargets(for phase: EnrolmentPhase, filled: Set<EnrolmentPose>) -> [EnrolmentPose]? {
        switch phase {
        case .review:
            return nil
        case .recapturing(let pose):
            return filled.contains(pose) ? [] : [pose]
        case .harvesting:
            return Self.allPoses.filter { !filled.contains($0) }
        }
    }

    /// A usable face that matched no needed slot: count it and, past the threshold, surface a single calm
    /// nudge toward the first still-empty slot.
    private func advanceNoMatchAndMaybeNudge(targets: [EnrolmentPose]) {
        lock.lock()
        framesSinceProgress += 1
        let shouldNudge = framesSinceProgress >= nudgeAfterFrames
        lock.unlock()
        guard shouldNudge, let next = targets.first else { return }
        DispatchQueue.main.async {
            if self.nudge != next.nudge { self.nudge = next.nudge }
        }
    }

    /// No usable face this frame (none, multiple, no pose, or sub-threshold quality): reset the quality
    /// streak AND the no-progress counter, and clear any standing nudge. We only nudge while a real face
    /// is present but pointed the wrong way — not into an empty room.
    private func resetStreak() {
        lock.lock(); qualityStreak = 0; framesSinceProgress = 0; lock.unlock()
        DispatchQueue.main.async { if self.nudge != nil { self.nudge = nil } }
    }

    /// A usable face is present but in the wrong bucket: reset the quality streak but keep counting toward
    /// a nudge (handled by `advanceNoMatchAndMaybeNudge`). "No progress", not "no face".
    private func resetStreakKeepingNudgeCounter() {
        lock.lock(); qualityStreak = 0; lock.unlock()
    }

    /// Mirror the developer live-score readout to main, skipping a hop when the value is unchanged so the
    /// camera queue isn't dispatching to main on every quiet frame. Called from the camera-queue harvest
    /// loop only; display-only, never part of the capture decision.
    private func publishLiveScore(_ value: Double?) {
        DispatchQueue.main.async {
            if self.liveScore != value { self.liveScore = value }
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
