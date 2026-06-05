import SwiftUI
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

/// Guided enrolment: prompts one pose at a time, auto-captures a template when the head pose
/// matches and is held briefly, buzzes, and advances. Captures one embedding per pose so a
/// single pose can be redone. Not @MainActor; @Published mutations are dispatched to main.
final class EnrolmentModel: NSObject, ObservableObject {
    @Published var name: String = ""
    @Published var previewImage: CGImage?
    @Published private(set) var currentPose: EnrolmentPose = .straight
    @Published private(set) var captured: Set<EnrolmentPose> = []
    @Published private(set) var cameraIsFront: Bool = true
    /// Has the user deliberately begun capture? The camera and pose detection stay idle until this
    /// flips true via `start()`. Replaces the old "fire the camera the instant the screen appears"
    /// behaviour — beginning biometric capture is now a chosen action, not a side effect of navigation.
    @Published private(set) var hasStarted: Bool = false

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

    /// Deliberately begin capture: spin up the camera and arm pose detection. Idempotent — calling it
    /// again while already started is a no-op, so a re-render can't double-start the session.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        haptic.prepare(); camera.configure(); camera.start()
    }
    func stop() { camera.stop() }

    func flipCamera() {
        camera.switchCamera()
        // camera.position updates on the camera queue; mirror it for the UI/label.
        DispatchQueue.main.async { self.cameraIsFront = (self.camera.position == .front) }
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
        DispatchQueue.main.async { self.previewImage = frame }

        lock.lock(); let target = workingPose; let done = templates.count >= Self.allPoses.count; lock.unlock()
        guard !done else { return }

        guard let faces = try? pipeline.detectFaces(in: frame),
              faces.count == 1,
              let yaw = faces[0].yaw, let pitch = faces[0].pitch else {
            lock.lock(); holdCount = 0; lock.unlock()   // no single clear face -> reset hold
            return
        }

        guard Self.matches(target, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront) else {
            lock.lock(); holdCount = 0; lock.unlock()
            return
        }

        lock.lock(); holdCount += 1; let ready = holdCount >= holdFramesRequired; lock.unlock()
        // Enrol via the SAME standardise + landmark-align crop the recognition kernel uses
        // (FaceAlignment), so the stored template and the probe at capture time live in one
        // canonical space and are directly comparable (issue #44). Was a bare rect crop.
        guard ready,
              let crop = FaceAlignment.alignedCrop(frame, faces[0]),
              let embedding = try? pipeline.embed(face: crop) else { return }

        lock.lock()
        templates[target] = embedding
        holdCount = 0
        workingPose = Self.allPoses.first { templates[$0] == nil } ?? target
        let capturedNow = Set(templates.keys)
        let nextPose = workingPose
        lock.unlock()

        DispatchQueue.main.async {
            self.captured = capturedNow
            self.currentPose = nextPose
            self.haptic.notificationOccurred(.success)   // buzz: this pose was captured
        }
    }
}

extension EnrolmentModel: CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // s.position is updated on this same camera queue, so reading it here is consistent.
        offer(frame: frame, cameraIsFront: s.position == .front)
    }
}
