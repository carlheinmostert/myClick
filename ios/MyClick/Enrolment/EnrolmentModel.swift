import SwiftUI
import CoreGraphics
import UIKit
import RecognitionKit

/// The six enrolment looks, in slot order. The harvester fills these as the subject moves naturally;
/// it does NOT march through them one at a time.
enum EnrolmentPose: Int, CaseIterable, Identifiable {
    case straight, left, right, up, down, smile
    var id: Int { rawValue }

    /// Short label shown inside an empty slot (what look that slot is waiting for).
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

/// Where the enrolment flow is right now. Capture (harvest or single-slot recapture) vs review.
enum EnrolmentPhase: Equatable {
    /// Filling whichever of the six slots are still empty, in any order, as the subject moves.
    case harvesting
    /// Hunting for exactly one look (a redo): every other angle is ignored until this slot fills.
    case recapturing(EnrolmentPose)
    /// All six slots filled (or returned from a recapture); the user names + confirms here.
    case review
}

/// Continuous-harvest enrolment.
///
/// The camera runs the whole time. Every live frame is checked for a single, large-enough, sharp face;
/// when one matches the angle bucket of a still-empty slot, that slot is captured: the face crop is
/// kept IN MEMORY ONLY, the slot animates to show the actual thumbnail, and a light haptic fires. The
/// user is never asked to hold a pose — slots fill themselves as they move (orbiting a child, or
/// turning their own head). When all six are filled we go to review. From review the user can redo any
/// one slot (targeted recapture) or confirm; on confirm the six in-memory crops are embedded and then
/// zeroed. No frame or crop is ever written to disk.
///
/// Not @MainActor; @Published mutations are dispatched to main. Canonical capture state is guarded by
/// `lock` because it is touched from both the camera background queue and the UI.
final class EnrolmentModel: NSObject, ObservableObject {
    @Published var name: String = ""
    @Published var previewImage: CGImage?
    @Published private(set) var phase: EnrolmentPhase = .harvesting
    /// The captured face thumbnails, by slot. Presence drives the filled/empty slot UI (no colour).
    @Published private(set) var thumbnails: [EnrolmentPose: CGImage] = [:]
    /// A single, calm hint ("Turn your head left"), or nil for a quiet screen. One at a time.
    @Published private(set) var nudge: String?
    @Published private(set) var cameraIsFront: Bool = true

    let camera: CameraSession
    private let pipeline: RecognitionPipeline
    private let quality = FaceQualityGate()
    private let haptic = UINotificationFeedbackGenerator()

    // MARK: - Tunables

    /// Three-quarter turn threshold for the left/right slots. The old discrete drill used 0.22 (a gentle
    /// turn); the harvest wants a clearly stronger three-quarter view so left/right templates are
    /// genuinely off-axis. Start at 0.32 and tune on device.
    // TODO(tune-on-device): three-quarter turn threshold; tuned with Carl on a real device.
    static let turnThreshold: Double = 0.32

    /// A frame must clear the sharpness gate this many times in a row before it is harvested. A light
    /// stability check (not the old rigid 4-frame pose hold) so a single mid-motion blurry frame that
    /// happens to land in a bucket does not fill a slot.
    private let sharpStreakRequired = 2

    /// After this many consecutive frames with a usable face that matches NO still-needed slot, surface
    /// a single calm nudge toward the next empty slot. Keeps the live screen quiet most of the time.
    private let nudgeAfterFrames = 12

    // MARK: - Canonical state (guarded by `lock`)

    private let lock = NSLock()
    /// The in-memory face crops, one per filled slot. Held ONLY here until confirm/cancel/dismiss, then
    /// zeroed (references dropped, backing buffers freed). NEVER written to disk.
    private var crops: [EnrolmentPose: CGImage] = [:]
    /// Canonical phase read by the camera background queue (the @Published `phase` mirrors it for the
    /// UI). Kept under the lock so the harvest loop never has to hop to main to learn what to capture.
    private var workingPhase: EnrolmentPhase = .harvesting
    private var sharpStreak = 0
    private var framesSinceProgress = 0

    init(pipeline: RecognitionPipeline) {
        self.pipeline = pipeline
        self.camera = CameraSession(position: .front)   // selfie by default; flip for others
        super.init()
        camera.delegate = self
        self.name = Self.defaultName()
    }

    /// A unique-ish default label so a just-created, un-renamed person is still distinguishable.
    /// The roster keys on a UUID, not the name, so this is for clarity, not key uniqueness.
    static func defaultName() -> String {
        "Member " + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(4).uppercased()
    }

    static let allPoses = EnrolmentPose.allCases

    static func isComplete(filledCount: Int) -> Bool { filledCount >= allPoses.count }

    /// Whether the live head pose satisfies a target pose. The front camera is mirrored, which flips
    /// apparent left/right, so we negate yaw for the front camera. Signs/thresholds are tuned on device
    /// (flip a single comparison if "left" triggers on a right turn, etc.).
    static func matches(_ pose: EnrolmentPose, yaw: Double, pitch: Double, cameraIsFront: Bool,
                        center: Double = 0.12, turn: Double = turnThreshold, nod: Double = 0.16,
                        smileCenter: Double = 0.30) -> Bool {
        // Tuned on device: front (mirrored) and rear cameras are mirror-opposite in yaw, and the
        // reported pitch reads inverted, so negate it for both.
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

    func start() { haptic.prepare(); camera.configure(); camera.start() }
    func stop() { camera.stop() }

    func flipCamera() {
        camera.switchCamera()
        // camera.position updates on the camera queue; mirror it for the UI/label.
        DispatchQueue.main.async { self.cameraIsFront = (self.camera.position == .front) }
    }

    /// Clear everything and start a fresh person with a new default name. Zeroes any held crops.
    func reset() {
        lock.lock()
        crops.removeAll()
        workingPhase = .harvesting
        sharpStreak = 0
        framesSinceProgress = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails = [:]
            self.nudge = nil
            self.phase = .harvesting
            self.name = Self.defaultName()
        }
    }

    /// Move to review (all six are filled). Called from the harvest loop.
    private func enterReview() {
        lock.lock(); workingPhase = .review; lock.unlock()
        DispatchQueue.main.async {
            self.nudge = nil
            self.phase = .review
        }
    }

    /// Redo exactly one slot: drop its crop and hunt for ONLY that look, ignoring all other angles.
    func recapture(_ pose: EnrolmentPose) {
        lock.lock()
        crops[pose] = nil
        workingPhase = .recapturing(pose)
        sharpStreak = 0
        framesSinceProgress = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.thumbnails[pose] = nil
            self.nudge = pose.nudge
            self.phase = .recapturing(pose)
        }
    }

    /// Build the person from the six in-memory crops by embedding each, then zero the crops. Returns
    /// nil (and zeroes nothing) if the set is incomplete or the name is blank — no partial enrolment.
    func confirmEnrolment() -> EnrolledPerson? {
        lock.lock(); let snapshot = crops; lock.unlock()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isComplete(filledCount: snapshot.count), !trimmed.isEmpty else { return nil }

        // Embed in canonical slot order so templates are stored consistently.
        var templates: [Embedding] = []
        for pose in Self.allPoses {
            guard let crop = snapshot[pose], let e = try? pipeline.embed(face: crop) else {
                return nil   // fail loud: do not persist a person missing a template
            }
            templates.append(e)
        }
        let person = EnrolledPerson(name: trimmed, templates: templates)
        zeroCrops()
        return person
    }

    /// Drop all in-memory crops (and their thumbnails). The only references are here, so clearing the
    /// dictionary releases the CoreGraphics backing buffers. Call on confirm, cancel, dismiss, or
    /// app-background. Idempotent.
    func zeroCrops() {
        lock.lock()
        crops.removeAll()
        lock.unlock()
        DispatchQueue.main.async { self.thumbnails = [:] }
    }

    // MARK: - Harvest loop

    /// Called per live frame on the camera background queue.
    private func offer(frame: CGImage, cameraIsFront: Bool) {
        DispatchQueue.main.async { self.previewImage = frame }

        // Read phase + still-needed slots under the lock (no hop to main).
        lock.lock()
        let phaseNow = workingPhase
        let filled = Set(crops.keys)
        lock.unlock()
        guard let targets = neededTargets(for: phaseNow, filled: filled), !targets.isEmpty else {
            return   // review (or nothing needed): the loop does no capturing
        }

        // Require exactly one clear face with pose. No face / multiple faces / no pose -> skip silently
        // and reset the sharp streak (do NOT capture garbage to "make progress").
        guard let faces = try? pipeline.detectFaces(in: frame),
              faces.count == 1,
              let yaw = faces[0].yaw, let pitch = faces[0].pitch else {
            resetStreak()
            return
        }
        let face = faces[0]

        // Face must be large enough in the frame to crop a faithful embedding.
        let frameSize = CGSize(width: frame.width, height: frame.height)
        guard quality.faceIsLargeEnough(faceRect: face.rect, frameSize: frameSize) else {
            resetStreak()
            return
        }

        // Which needed slot does this pose fall into? In harvest, the first matching slot in canonical
        // order wins (a frontal face fills `.straight` before `.smile`). In recapture, `targets` is the
        // single slot, so only that look matches.
        guard let slot = targets.first(where: {
            Self.matches($0, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront)
        }) else {
            // A usable face, but it is not in any needed bucket. After a while, nudge toward a slot.
            advanceNoMatchAndMaybeNudge(targets: targets)
            resetStreakKeepingNudgeCounter()
            return
        }

        // Quality gate the crop: motion-blurred mid-turn frames are skipped (no garbage capture).
        guard let crop = frame.cropping(to: face.rect), quality.cropIsSharp(crop) else {
            resetStreak()
            return
        }

        // Light stability: require a short sharp streak so one fluke sharp-enough mid-motion frame
        // doesn't fill a slot.
        lock.lock()
        sharpStreak += 1
        let ready = sharpStreak >= sharpStreakRequired
        lock.unlock()
        guard ready else { return }

        capture(crop: crop, into: slot)
    }

    /// Store a crop into a slot, surface its thumbnail with a haptic, and advance the phase if the set
    /// is now complete or the single recapture is done.
    private func capture(crop: CGImage, into slot: EnrolmentPose) {
        lock.lock()
        crops[slot] = crop
        sharpStreak = 0
        framesSinceProgress = 0
        let filledNow = Set(crops.keys)
        let wasRecapturing: Bool = { if case .recapturing = workingPhase { return true } else { return false } }()
        lock.unlock()

        DispatchQueue.main.async {
            self.thumbnails[slot] = crop
            self.nudge = nil
            self.haptic.notificationOccurred(.success)   // light buzz: this slot was captured
        }
        // All six filled -> review. A single-slot redo grabbed its one frame -> back to review.
        if Self.isComplete(filledCount: filledNow.count) || wasRecapturing {
            enterReview()
        }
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

    /// A usable face that matched no needed slot: count it and, past the threshold, surface a single
    /// calm nudge toward the first still-empty slot.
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

    /// No usable face this frame (none, multiple, too small, no pose, or blurry crop): reset the sharp
    /// streak AND the no-progress counter, and clear any standing nudge. We only nudge while a real
    /// face is present but pointed the wrong way — not into an empty room.
    private func resetStreak() {
        lock.lock(); sharpStreak = 0; framesSinceProgress = 0; lock.unlock()
        DispatchQueue.main.async { if self.nudge != nil { self.nudge = nil } }
    }

    /// A usable face is present but in the wrong bucket: reset the sharp streak but keep counting toward
    /// a nudge (handled by `advanceNoMatchAndMaybeNudge`). "No progress", not "no face".
    private func resetStreakKeepingNudgeCounter() {
        lock.lock(); sharpStreak = 0; lock.unlock()
    }
}

extension EnrolmentModel: CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // s.position is updated on this same camera queue, so reading it here is consistent.
        offer(frame: frame, cameraIsFront: s.position == .front)
    }
}
